import AVFoundation
import Foundation
import Observation
import Translation

/// 把擷取、辨識、翻譯串起來的協調層，也是 UI 唯一讀的狀態來源。
@MainActor
@Observable
final class CaptionController {

    struct Line: Identifiable, Sendable {
        let id = UUID()
        let at = Date()
        var original: String
        var translated: String?
    }

    enum State: Equatable {
        case idle
        case preparing(String)
        case running
        case failed(String)
    }

    private let log = AppLog("controller")

    // MARK: - UI 讀的狀態

    /// 字幕面板上的歷史，可以用滾輪往回看。
    /// 停止、切換語言或翻譯都不清空——只有關掉 app 才重來；逐字稿的內容另外在 `records`。
    private(set) var lines: [Line] = []
    /// 最近一次定稿跳出來的那一批句子，面板上加高光，直到下一批出現。
    /// 一段長的定稿會切成好幾句同時跳出，沒有高光的話混在舊句子裡分不出哪些是新的。
    private(set) var latestLineIDs: Set<UUID> = []
    /// 還在變動中的那一句，灰字顯示。
    private(set) var volatileText: String = ""
    private(set) var state: State = .idle
    /// 語言包還沒下載時，UI 要掛 .translationTask 來觸發系統的下載提示。
    private(set) var pendingTranslationConfiguration: TranslationSession.Configuration?
    /// 逐字稿檔案位置，UI 可以拿去開啟。開 app 或按停止再開始才換新的一份。
    private(set) var transcriptURL: URL?

    /// 要聽的語音是哪種語言。SpeechTranscriber 一次只能認一種，不會自動偵測。
    enum SourceLanguage: String, CaseIterable, Sendable {
        case english
        case chinese

        var title: String {
            switch self {
            case .english: "英文語音"
            case .chinese: "中文語音"
            }
        }

        var language: Locale.Language {
            switch self {
            case .english: Locale.Language(identifier: "en-US")
            // zh-TW 的辨識結果直接是繁體字。
            case .chinese: Locale.Language(identifier: "zh-Hant-TW")
            }
        }

        /// 中文語音本來就是中文，再翻成中文沒有意義。
        var needsTranslation: Bool { self != .chinese }
    }

    private static let sourceDefaultsKey = "sourceLanguage"

    /// 選擇會記住，下次開 app 沿用。
    private(set) var source: SourceLanguage =
        UserDefaults.standard.string(forKey: sourceDefaultsKey)
            .flatMap(SourceLanguage.init(rawValue:)) ?? .english

    var sourceLanguage: Locale.Language { source.language }
    var targetLanguage = Locale.Language(identifier: "zh-Hant-TW")
    /// 面板保留的歷史句數上限。一小時大約幾百句，上限只是防止開著好幾天把記憶體吃光。
    var historyLimit = 2000

    /// 關掉就只顯示語音轉出來的原文，不翻譯也不會去碰語言包。
    private(set) var translationEnabled = true

    /// 這一輪實際會不會翻譯：開關打開，而且來源語言不是中文。
    var translationActive: Bool { translationEnabled && source.needsTranslation }

    var isRunning: Bool { state == .running }

    // MARK: - 完整歷史

    private struct Record {
        let id: UUID
        let at: Date
        let original: String
        var translated: String?
    }

    /// 逐字稿的全部內容。切換語言、翻譯接著寫同一份；按停止再開始才重來。
    private var records: [Record] = []
    private var writer: TranscriptWriter?
    /// 每次開始時語言或翻譯跟上一次不同，就在逐字稿這個位置插一行說明，
    /// 讀的人才知道下面為什麼換了語言。key 是 records 的索引。
    private var sessionNotes: [Int: String] = [:]
    /// 上一次開始時的設定，用來判斷要不要插說明。
    private var lastSessionSettings: String?
    /// 使用者按了停止：下次開始要開一份新的逐字稿。
    /// 切換語言／翻譯也會在內部停止再開始，但那不算，照樣接著寫同一份。
    private var newTranscriptPending = false
    private var transcriptDirty = false
    private var flushTask: Task<Void, Never>?

    // MARK: - 元件

    private var capture: SystemAudioCapture?
    private var transcription: TranscriptionEngine?
    private var translation: TranslationEngine?
    /// 這一輪辨識的音訊起點，換算字幕在錄音裡的時間用。
    private var sessionClock: SessionClock?

    // MARK: - 錄音

    /// 錄音跟辨識各自擷取：切換語言、翻譯時辨識會重開，錄音不受影響、不中斷。
    private var recorder: AudioRecorder?
    private var subtitleWriter: SubtitleWriter?
    /// 這次錄音的字幕。翻譯開關中途切換，後面的句子就跟著變成只有原文或雙語。
    private var cues: [SubtitleCue] = []
    private var subtitlesDirty = false
    /// 開始、停止錄音要等擷取啟停，期間再按按鈕不理會。
    private var recordingBusy = false
    /// 控制列顯示錄了多久用。
    private(set) var recordingStartedAt: Date?
    /// 最近一次錄音的檔案，打開資料夾時選它。
    private(set) var recordingURL: URL?

    var isRecording: Bool { recordingStartedAt != nil }

    // MARK: - 設定

    /// 切換翻譯。執行中切換會在內部重開辨識流程——翻譯引擎必須在開始時就決定要不要
    /// 初始化（關掉時連語言包下載提示都不該跳），中途接上沒有乾淨的做法。
    /// 面板上的歷史不受影響，看起來就像字幕一路沒斷。
    func setTranslationEnabled(_ enabled: Bool) async {
        guard enabled != translationEnabled else { return }
        translationEnabled = enabled
        log.info("翻譯開關 = \(enabled)")
        guard isRunning else { return }
        await stop()
        await start()
    }

    /// 切換要聽的語言。執行中切換會在內部重開辨識流程——辨識器在建立時就綁定語言，
    /// 而且不同語言要用不同的語音模型。面板上的歷史保留。
    func setSource(_ newSource: SourceLanguage) async {
        guard newSource != source else { return }
        source = newSource
        UserDefaults.standard.set(newSource.rawValue, forKey: Self.sourceDefaultsKey)
        log.info("來源語言 = \(newSource.rawValue)")
        guard isRunning else { return }
        await stop()
        await start()
    }

    /// iCloud 同步把另一台 Mac 選的語言寫進 UserDefaults 後呼叫。
    /// 字幕正在跑時不切：別台 Mac 的操作不該讓這台的字幕中途斷掉重開，下次按開始前再套用。
    func reloadSourceFromDefaults() {
        guard !isRunning,
              let saved = UserDefaults.standard.string(forKey: Self.sourceDefaultsKey)
                .flatMap(SourceLanguage.init(rawValue:)),
              saved != source else { return }
        source = saved
        log.info("來源語言（iCloud 同步）= \(saved.rawValue)")
    }

    // MARK: - 啟停

    func start() async {
        guard case .idle = state else { return }
        // 執行中收到的同步語言在這裡補上。
        reloadSourceFromDefaults()
        guard TranscriptionEngine.isAvailable else {
            state = .failed("這台 Mac 不支援系統語音辨識。")
            return
        }

        // lines 不清：面板歷史保留到關掉 app。records（逐字稿）只有使用者按過停止才重來；
        // 切換語言、翻譯接著寫同一份。
        volatileText = ""
        if newTranscriptPending {
            newTranscriptPending = false
            resetTranscript()
        }

        do {
            // 1. 確認語言並下載模型
            state = .preparing("正在準備語音模型…")
            let requested = Locale(identifier: sourceLanguage.maximalIdentifier)
            guard let locale = await TranscriptionEngine.resolveLocale(requested) else {
                state = .failed("語音辨識不支援 \(requested.identifier)。")
                return
            }

            let transcription = TranscriptionEngine()
            self.transcription = transcription
            let format = try await transcription.prepare(locale: locale)

            // 2. 逐字稿檔案：整個 app 只開一份，第一次開始時建立。
            let settings = translationActive
                ? "\(source.title)，翻譯成中文" : "\(source.title)，不翻譯"
            if writer == nil {
                writer = try? TranscriptWriter(startedAt: Date(), settings: settings)
                transcriptURL = writer?.fileURL
            }

            // 3. 翻譯。關掉時完全不碰，連語言包提示都不會跳。
            if translationActive {
                state = .preparing("正在準備翻譯…")
                let translation = TranslationEngine(source: sourceLanguage, target: targetLanguage)
                self.translation = translation
                await translation.setDelivery { [weak self] id, text in
                    Task { @MainActor [weak self] in
                        self?.fill(id: id, translated: text)
                    }
                }
                switch await translation.prepare() {
                case .ready:
                    Task { await translation.runInstalled() }
                case .needsDownload:
                    // 沒裝的話只有 SwiftUI 的 .translationTask 能叫出系統下載提示，
                    // 之後 session 也必須留在那個 closure 裡。
                    pendingTranslationConfiguration = TranslationSession.Configuration(
                        source: sourceLanguage, target: targetLanguage
                    )
                case .unsupported:
                    log.notice("不支援的翻譯語言對，只顯示原文")
                }
            }

            if let last = lastSessionSettings, last != settings {
                sessionNotes[records.count] = "（以下改為\(settings)）"
                transcriptDirty = true
            }
            lastSessionSettings = settings

            // 4. 開辨識串流
            state = .preparing("正在啟動辨識…")
            // clock 在下面建擷取時才有；先用 box 讓 closure 拿得到這一輪自己的那個，
            // 內部重開後舊一輪晚到的結果也不會套到新一輪的起點。
            let clockBox = ClockBox()
            try await transcription.start { [weak self] segments in
                Task { @MainActor [weak self] in
                    self?.handle(segments, clock: clockBox.clock)
                }
            }

            // 5. 開音訊擷取，格式對齊辨識器要的
            state = .preparing("正在擷取系統音訊…")
            let capture = SystemAudioCapture(targetFormat: format)
            let clock = SessionClock()
            sessionClock = clock
            clockBox.clock = clock
            capture.onBuffer = { buffer in
                clock.mark(bufferDuration: Double(buffer.frameLength) / buffer.format.sampleRate)
                transcription.feed(buffer)
            }
            capture.onStop = { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.state = .failed(error.localizedDescription)
                    await self?.stop(resetState: false)
                }
            }
            try await capture.start()
            self.capture = capture

            startFlushLoop()
            state = .running
            log.info("字幕已開始（\(source.rawValue)，翻譯 \(translationActive ? "開" : "關")）")
        } catch {
            log.error("啟動失敗：\(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            await stop(resetState: false)
        }
    }

    func stop(resetState: Bool = true) async {
        flushTask?.cancel()
        flushTask = nil
        flush()

        await capture?.stop()
        capture = nil
        await transcription?.stop()
        transcription = nil
        await translation?.shutdown()
        translation = nil
        pendingTranslationConfiguration = nil
        revealPending()
        volatileText = ""
        if resetState { state = .idle }
    }

    /// 換一份新的逐字稿：下次開始時建立新檔。
    private func resetTranscript() {
        writer = nil
        records.removeAll()
        sessionNotes.removeAll()
        lastSessionSettings = nil
        transcriptDirty = false
    }

    /// 控制列的開始／停止。只有這裡的停止會讓下次開新逐字稿。
    func toggle() async {
        switch state {
        case .running, .preparing:
            await stop()
            newTranscriptPending = true
            // 停止字幕就是這段結束了，錄音一起收，免得錄下一段沒有字幕的聲音。
            await stopRecording()
        case .idle, .failed:
            state = .idle
            await start()
        }
    }

    // MARK: - 結果處理

    /// 同一個辨識結果切出來的句子整批處理，高光才能標成同一批。
    private func handle(_ segments: [TranscriptionEngine.Segment], clock: SessionClock?) {
        let finals = segments.filter(\.isFinal)
        guard !finals.isEmpty else {
            if let last = segments.last { volatileText = last.text }
            return
        }
        volatileText = ""
        let newLines = finals.map { handleFinal($0, clock: clock) }
        if UserDefaults.standard.object(forKey: Self.revealOneByOneKey) as? Bool ?? true {
            pendingLines += newLines
            startRevealLoop()
        } else {
            revealPending()
            appendToPanel(newLines)
            latestLineIDs = Set(newLines.map(\.id))
        }
    }

    /// 逐字稿、錄音字幕、翻譯都立刻處理；面板要不要馬上顯示由呼叫端決定。
    private func handleFinal(_ segment: TranscriptionEngine.Segment, clock: SessionClock?) -> Line {
        let line = Line(original: segment.text)
        log.info("定稿第 \(records.count + 1) 句（\(segment.text.count) 字）")

        records.append(Record(id: line.id, at: line.at, original: line.original))
        transcriptDirty = true
        addCue(for: line, segment: segment, clock: clock)

        // 只翻定稿的句子。暫定內容每秒變好幾次，翻了也只是閃爍。
        translation?.enqueue(id: line.id, text: segment.text)
        return line
    }

    // MARK: - 逐句出現

    nonisolated static let revealOneByOneKey = "revealOneByOne"
    /// 已定稿、還沒放上面板的句子。
    private var pendingLines: [Line] = []
    private var revealTask: Task<Void, Never>?
    /// 上一句放上面板的時間，用來排下一句的間隔。
    private var lastRevealAt = Date.distantPast

    /// 一句接一句放上面板。
    ///
    /// 為什麼：講者一路不停時，一段定稿會切成好幾句同時到，一次全跳出來分不清新舊。
    /// 第一句不用等（跟原本一樣，原文先出、譯文隨後補上，延遲不變）；後面的句子
    /// 每句至少隔 `revealInterval`，而且等它的譯文到了才出現，原文譯文一起跳。
    /// 積太多句（跟不上講者）時縮短間隔，免得字幕越拖越晚。
    private func startRevealLoop() {
        guard revealTask == nil else { return }
        revealTask = Task { [weak self] in
            while let self, !Task.isCancelled, let next = self.pendingLines.first {
                let backlog = self.pendingLines.count
                let interval: TimeInterval = backlog >= 4 ? 0.5 : backlog >= 3 ? 0.9 : 1.5
                let wait = interval - Date().timeIntervalSince(self.lastRevealAt)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                // 排在後面的句子才等譯文，最多 3 秒（翻譯卡住時原文還是要出來）；
                // 不用排隊的那句照舊立刻出現，平常的延遲不變。
                let deadline = Date().addingTimeInterval(3)
                while wait > 0, self.translationActive, self.translation != nil,
                      self.pendingLines.first?.id == next.id,
                      self.pendingLines.first?.translated == nil, Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, let first = self.pendingLines.first else { break }
                self.pendingLines.removeFirst()
                self.appendToPanel([first])
                self.latestLineIDs = [first.id]
                self.lastRevealAt = Date()
            }
            self?.revealTask = nil
        }
    }

    /// 剩下的一次放上面板。停止字幕、或使用者關掉逐句出現時用，句子不能卡在佇列裡。
    private func revealPending() {
        revealTask?.cancel()
        revealTask = nil
        guard !pendingLines.isEmpty else { return }
        appendToPanel(pendingLines)
        latestLineIDs = Set(pendingLines.map(\.id))
        pendingLines.removeAll()
    }

    private func appendToPanel(_ newLines: [Line]) {
        lines += newLines
        if lines.count > historyLimit {
            lines.removeFirst(lines.count - historyLimit)
        }
    }

    private func fill(id: UUID, translated: String) {
        if let index = records.firstIndex(where: { $0.id == id }) {
            records[index].translated = translated
            transcriptDirty = true
            // 停止後才到的譯文：flush 迴圈已經停了，直接寫，逐字稿才不會缺最後幾句譯文。
            if flushTask == nil, let writer {
                transcriptDirty = false
                writer.save(paragraphs())
            }
        }
        if let index = cues.firstIndex(where: { $0.id == id }) {
            cues[index].translated = translated
            subtitlesDirty = true
            // 停止後才到的譯文：flush 迴圈已經停了，直接寫。
            if flushTask == nil { flushSubtitles() }
        }
        if let index = pendingLines.firstIndex(where: { $0.id == id }) {
            pendingLines[index].translated = translated
            return
        }
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            // 原句已經超出歷史上限被丟掉了，但逐字稿還是收得到。
            return
        }
        log.info("譯文填入第 \(index + 1) 行（\(translated.count) 字）")
        lines[index].translated = translated
    }

    /// SwiftUI 的 .translationTask 把 session 交進來。
    ///
    /// 這個 call 會一直不返回，直到字幕停止——必須如此：session 只在
    /// `.translationTask` 的 closure 範圍內有效，離開就不能再用。
    func runTranslation(with session: TranslationSession) async {
        guard let translation else { return }
        await translation.run(with: session)
    }

    // MARK: - 逐字稿

    /// 每秒檢查一次有沒有變動。用定時 flush 而不是每句立刻寫，
    /// 是因為譯文會晚到，每次變動都重寫檔案太浪費。
    private func startFlushLoop() {
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.flush() }
            }
        }
    }

    private func flush() {
        flushSubtitles()
        guard transcriptDirty, let writer else { return }
        transcriptDirty = false
        writer.save(paragraphs())
    }

    /// 逐字稿跟字幕面板一樣一句一段：句子已經在辨識端依長度與語意切好，
    /// 讀逐字稿時能對回字幕上看到的那一句，譯文也緊跟在自己的原文下面。
    private func paragraphs() -> [TranscriptWriter.Paragraph] {
        records.enumerated().flatMap { index, record in
            let paragraph = TranscriptWriter.Paragraph(original: record.original,
                                                       translated: record.translated)
            // 切換語言或翻譯的位置，說明放在該句前面。
            if let note = sessionNotes[index] {
                return [TranscriptWriter.Paragraph(original: note, translated: nil), paragraph]
            }
            return [paragraph]
        }
    }

    // MARK: - 錄音

    /// 控制列的錄音鈕。開始錄音時字幕還沒開就一起開；停止錄音只收錄音，字幕照跑。
    func toggleRecording() async {
        guard !recordingBusy else { return }
        if isRecording {
            await stopRecording()
        } else {
            await startRecording()
        }
    }

    private func startRecording() async {
        recordingBusy = true
        defer { recordingBusy = false }

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let folder = TranscriptWriter.folder
        let url = folder.appending(path: "錄音-\(stamp.string(from: Date())).m4a")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let recorder = try AudioRecorder(url: url)
            recorder.onStop = { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.log.error("錄音擷取中止：\(error.localizedDescription)")
                    await self?.stopRecording()
                }
            }
            // 先開錄音再開字幕：字幕一開始抓到的話也在錄音範圍內。
            try await recorder.start()
            self.recorder = recorder
            subtitleWriter = SubtitleWriter(audioURL: url)
            cues = []
            subtitlesDirty = true
            recordingURL = url
            recordingStartedAt = Date()
        } catch {
            log.error("開始錄音失敗：\(error.localizedDescription)")
            state = .failed("無法錄音：\(error.localizedDescription)")
            return
        }

        switch state {
        case .idle, .failed:
            state = .idle
            await start()
            if case .failed = state { await stopRecording() }
        case .running, .preparing:
            break
        }
    }

    func stopRecording() async {
        guard let recorder else { return }
        self.recorder = nil
        recordingStartedAt = nil
        await recorder.stop()
        subtitlesDirty = true
        flushSubtitles()
        log.info("錄音已存：\(recorder.audioURL.lastPathComponent)，字幕 \(cues.count) 句")
    }

    /// 定稿的句子換算成錄音裡的時間。沒在錄音、或這句在按下錄音之前就講完了，都不收。
    private func addCue(for line: Line, segment: TranscriptionEngine.Segment, clock: SessionClock?) {
        guard let recorder, let recordOrigin = recorder.originDate else { return }
        let start: TimeInterval
        let end: TimeInterval
        if let sessionOrigin = clock?.origin,
           let speechStart = segment.speechStart, let speechEnd = segment.speechEnd {
            let offset = sessionOrigin.timeIntervalSince(recordOrigin)
            start = offset + speechStart
            end = offset + speechEnd
        } else {
            // 沒有逐字時間時退而求其次：定稿當下往前推兩秒。
            end = Date().timeIntervalSince(recordOrigin)
            start = end - 2
        }
        guard end > 0 else { return }
        cues.append(SubtitleCue(id: line.id, start: max(0, start), end: end,
                                original: line.original, translated: nil))
        subtitlesDirty = true
    }

    private func flushSubtitles() {
        guard subtitlesDirty, let subtitleWriter else { return }
        subtitlesDirty = false
        subtitleWriter.save(cues)
    }

    // MARK: - 複製

    /// 面板上的全部歷史，純文字（跨越語言切換）。
    func historyText() -> String {
        linesAsText(lines)
    }

    /// 目前這份逐字稿從頭到現在的內容，跟檔案一樣一句一段、不含時間碼。
    func fullTranscriptText() -> String {
        TranscriptWriter.render(paragraphs())
    }

    private func linesAsText(_ lines: [Line]) -> String {
        lines.map { line in
            if let translated = line.translated {
                "\(line.original)\n\(translated)"
            } else {
                line.original
            }
        }
        .joined(separator: "\n\n")
    }
}


/// 辨識結果的 closure 比擷取早建立，用它把這一輪的 SessionClock 晚一步交進去。
private final class ClockBox: @unchecked Sendable {
    var clock: SessionClock?
}
