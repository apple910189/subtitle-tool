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

    /// 畫面上那幾行。只留最近幾句，完整內容在 `records` 和逐字稿檔案裡。
    private(set) var lines: [Line] = []
    /// 還在變動中的那一句，灰字顯示。
    private(set) var volatileText: String = ""
    private(set) var state: State = .idle
    /// 語言包還沒下載時，UI 要掛 .translationTask 來觸發系統的下載提示。
    private(set) var pendingTranslationConfiguration: TranslationSession.Configuration?
    /// 這一輪的逐字稿檔案位置，UI 可以拿去開啟。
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
    /// 畫面上保留幾行定稿字幕。
    var maxLines = 3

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

    private var records: [Record] = []
    private var writer: TranscriptWriter?
    private var transcriptDirty = false
    private var flushTask: Task<Void, Never>?

    // MARK: - 元件

    private var capture: SystemAudioCapture?
    private var transcription: TranscriptionEngine?
    private var translation: TranslationEngine?

    // MARK: - 設定

    /// 切換翻譯。執行中切換會重啟字幕——翻譯引擎必須在開始時就決定要不要
    /// 初始化（關掉時連語言包下載提示都不該跳），中途接上沒有乾淨的做法。
    func setTranslationEnabled(_ enabled: Bool) async {
        guard enabled != translationEnabled else { return }
        translationEnabled = enabled
        log.info("翻譯開關 = \(enabled)")
        guard isRunning else { return }
        await stop()
        await start()
    }

    /// 切換要聽的語言。執行中切換會重啟字幕——辨識器在建立時就綁定語言，
    /// 而且不同語言要用不同的語音模型。
    func setSource(_ newSource: SourceLanguage) async {
        guard newSource != source else { return }
        source = newSource
        UserDefaults.standard.set(newSource.rawValue, forKey: Self.sourceDefaultsKey)
        log.info("來源語言 = \(newSource.rawValue)")
        guard isRunning else { return }
        await stop()
        await start()
    }

    // MARK: - 啟停

    func start() async {
        guard case .idle = state else { return }
        guard TranscriptionEngine.isAvailable else {
            state = .failed("這台 Mac 不支援系統語音辨識。")
            return
        }

        lines.removeAll()
        records.removeAll()
        volatileText = ""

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

            // 2. 逐字稿檔案
            let started = Date()
            writer = try? TranscriptWriter(
                startedAt: started,
                sourceLanguage: locale.identifier,
                targetLanguage: translationActive ? targetLanguage.maximalIdentifier : nil
            )
            transcriptURL = writer?.fileURL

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

            // 4. 開辨識串流
            state = .preparing("正在啟動辨識…")
            try await transcription.start { [weak self] segment in
                Task { @MainActor [weak self] in
                    self?.handle(segment)
                }
            }

            // 5. 開音訊擷取，格式對齊辨識器要的
            state = .preparing("正在擷取系統音訊…")
            let capture = SystemAudioCapture(targetFormat: format)
            capture.onBuffer = { buffer in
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
        writer = nil
        volatileText = ""
        if resetState { state = .idle }
    }

    func toggle() async {
        switch state {
        case .running, .preparing:
            await stop()
        case .idle, .failed:
            state = .idle
            await start()
        }
    }

    // MARK: - 結果處理

    private func handle(_ segment: TranscriptionEngine.Segment) {
        guard segment.isFinal else {
            volatileText = segment.text
            return
        }

        volatileText = ""
        let line = Line(original: segment.text)
        log.info("定稿第 \(records.count + 1) 句（\(segment.text.count) 字）")

        lines.append(line)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
        records.append(Record(id: line.id, at: line.at, original: line.original))
        transcriptDirty = true

        // 只翻定稿的句子。暫定內容每秒變好幾次，翻了也只是閃爍。
        translation?.enqueue(id: line.id, text: segment.text)
    }

    private func fill(id: UUID, translated: String) {
        if let index = records.firstIndex(where: { $0.id == id }) {
            records[index].translated = translated
            transcriptDirty = true
        }
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            // 譯文回來時原句已經捲出畫面了，但逐字稿還是收得到。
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

    func clear() {
        lines.removeAll()
        volatileText = ""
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
        guard transcriptDirty, let writer else { return }
        transcriptDirty = false
        writer.save(records.map {
            TranscriptWriter.Entry(at: $0.at, original: $0.original, translated: $0.translated)
        })
    }

    // MARK: - 複製

    /// 畫面上看得到的那幾行，純文字。
    func visibleTranscriptText() -> String {
        linesAsText(lines)
    }

    /// 這一輪從頭到現在的全部內容。
    func fullTranscriptText() -> String {
        linesAsText(records.map { Line(original: $0.original, translated: $0.translated) })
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
