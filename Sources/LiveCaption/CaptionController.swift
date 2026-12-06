import AVFoundation
import Foundation
import Observation
import OSLog
import Translation

/// 把擷取、辨識、翻譯串起來的協調層，也是 UI 唯一讀的狀態來源。
@MainActor
@Observable
final class CaptionController {

    struct Line: Identifiable, Sendable {
        let id = UUID()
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

    /// 已定稿的字幕，只留最近幾行。
    private(set) var lines: [Line] = []
    /// 還在變動中的那一句，灰字顯示。
    private(set) var volatileText: String = ""
    private(set) var state: State = .idle
    /// 語言包還沒下載時，UI 要掛 .translationTask 來觸發系統的下載提示。
    private(set) var pendingTranslationConfiguration: TranslationSession.Configuration?

    var sourceLanguage = Locale.Language(identifier: "en-US")
    var targetLanguage = Locale.Language(identifier: "zh-Hant-TW")
    /// 畫面上保留幾行定稿字幕。
    var maxLines = 3

    var isRunning: Bool { state == .running }

    // MARK: - 元件

    private var capture: SystemAudioCapture?
    private var transcription: TranscriptionEngine?
    private var translation: TranslationEngine?

    // MARK: - 啟停

    func start() async {
        guard case .idle = state else { return }
        guard TranscriptionEngine.isAvailable else {
            state = .failed("這台 Mac 不支援系統語音辨識。")
            return
        }

        lines.removeAll()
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

            // 2. 翻譯。不可用也不擋字幕，原文照常跑。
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
                // 語言包已裝，引擎自己開 session 消化佇列。
                Task { await translation.runInstalled() }
            case .needsDownload:
                // 沒裝的話只有 SwiftUI 的 .translationTask 能叫出系統下載提示，
                // 之後 session 也必須留在那個 closure 裡（見 TranslationEngine 的說明）。
                pendingTranslationConfiguration = TranslationSession.Configuration(
                    source: sourceLanguage, target: targetLanguage
                )
            case .unsupported:
                log.notice("不支援的翻譯語言對，只顯示原文")
            }

            // 3. 開辨識串流
            state = .preparing("正在啟動辨識…")
            try await transcription.start { [weak self] segment in
                Task { @MainActor [weak self] in
                    self?.handle(segment)
                }
            }

            // 4. 開音訊擷取，格式對齊辨識器要的
            state = .preparing("正在擷取系統音訊…")
            let capture = SystemAudioCapture(targetFormat: format)
            capture.onBuffer = { buffer in
                transcription.feed(buffer)
            }
            capture.onStop = { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.state = .failed(error.localizedDescription)
                    await self?.stop()
                }
            }
            try await capture.start()
            self.capture = capture

            state = .running
            log.info("字幕已開始")
        } catch {
            log.error("啟動失敗：\(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            await stop(resetState: false)
        }
    }

    func stop(resetState: Bool = true) async {
        await capture?.stop()
        capture = nil
        await transcription?.stop()
        transcription = nil
        await translation?.shutdown()
        translation = nil
        pendingTranslationConfiguration = nil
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
        // 只記長度不記內容：不想在硬碟上留下聽過的每一句話。
        log.info("定稿第 \(lines.count + 1) 句（\(segment.text.count) 字）")
        let line = Line(original: segment.text)
        lines.append(line)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }

        // 只翻定稿的句子。暫定內容每秒變好幾次，翻了也只是閃爍。
        translation?.enqueue(id: line.id, text: segment.text)
    }

    private func fill(id: UUID, translated: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            log.notice("譯文回來時原句已被捲掉，丟棄")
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
}
