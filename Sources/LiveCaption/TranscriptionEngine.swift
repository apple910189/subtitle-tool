import AVFoundation
import Foundation
import OSLog
import Speech

/// macOS 26 的 SpeechAnalyzer / SpeechTranscriber 包裝。
///
/// 全離線、不計費、模型由系統管理。和舊的 SFSpeechRecognizer 不同，
/// 這組 API 本來就是為長時間串流設計的，沒有一分鐘上限。
///
/// 回報兩種結果：
/// - volatile（暫定）：邊聽邊吐，會被後續內容改寫，用灰字顯示。
/// - final（定稿）：不會再變，用白字顯示，也只有這種才送去翻譯。
actor TranscriptionEngine {

    struct Segment: Sendable {
        let text: String
        let isFinal: Bool
        /// 第一個字開始、最後一個字結束的音訊時間（秒）。錄音字幕用來對時間。
        /// 不用整句的 range：它會把句尾的靜音也算進去，2.5 秒的停頓量出來只剩 0.5 秒。
        var speechStart: TimeInterval?
        var speechEnd: TimeInterval?
    }

    private let log = AppLog("stt")

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?

    /// 辨識器偏好的輸入格式，音訊擷取端要先轉成這個格式。
    private(set) var audioFormat: AVAudioFormat?

    // MARK: - 準備

    /// 確認這個語言有沒有支援，有的話回傳系統實際採用的 locale。
    static func resolveLocale(_ locale: Locale) async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }

    static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    /// 建立辨識器並確保模型已下載。第一次跑某個語言會從 Apple 下載，可能要等一下。
    /// 回傳音訊擷取端該用的格式。
    func prepare(locale: Locale) async throws -> AVAudioFormat {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            // volatileResults 給即時感，fastResults 讓定稿來得更早。
            reportingOptions: [.volatileResults, .fastResults],
            // 要逐字的時間範圍才量得出講者真正停了多久。
            attributeOptions: [.audioTimeRange]
        )
        self.transcriber = transcriber

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            log.info("開始下載 \(locale.identifier) 語音模型")
            try await request.downloadAndInstall()
            log.info("語音模型下載完成")
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber]
        ) else {
            throw EngineError.noCompatibleAudioFormat
        }
        audioFormat = format
        return format
    }

    // MARK: - 串流

    /// 開始辨識。`onSegments` 會在 actor 外的 Task 裡被呼叫。
    /// 一次回報一個結果切出來的所有句子：分開回報的話，呼叫端各開一個 Task 跳回主執行緒，
    /// 不保證照順序執行，句子可能前後顛倒。
    func start(onSegments: @escaping @Sendable ([Segment]) -> Void) async throws {
        guard let transcriber else { throw EngineError.notPrepared }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            // processLifetime：模型留在記憶體，避免每次啟停都重載。
            options: SpeechAnalyzer.Options(priority: .userInitiated,
                                            modelRetention: .processLifetime)
        )
        self.analyzer = analyzer

        resultsTask = Task { [log] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    guard !text.isEmpty else { continue }
                    // 每個 run 是一個詞（或字）與它的音訊時間；記下它在整段裡的字元位置，
                    // 切成短句後每一句才能算回自己的起訖時間（錄音字幕要用）。
                    var timed: [(range: Range<Int>, start: Double, end: Double)] = []
                    var offset = 0
                    for run in result.text.runs {
                        let count = result.text[run.range].characters.count
                        if let time = run.audioTimeRange {
                            timed.append((offset..<offset + count, time.start.seconds, time.end.seconds))
                        }
                        offset += count
                    }
                    func segment(_ chars: Range<Int>, _ string: String) -> Segment {
                        let inside = timed.filter { $0.range.overlaps(chars) }
                        return Segment(text: string, isFinal: result.isFinal,
                                       speechStart: inside.first?.start,
                                       speechEnd: inside.last?.end)
                    }

                    // 暫定結果照原樣顯示；只有定稿才切成短句，逐字稿、錄音字幕、翻譯都以切好的句子為單位（面板再接回整段顯示）。
                    let cuts = result.isFinal ? SentenceSplitter.cuts(in: text) : []
                    let chars = Array(text)
                    let bounds = [0] + cuts + [chars.count]
                    let segments = zip(bounds, bounds.dropFirst()).compactMap { from, to -> Segment? in
                        let piece = String(chars[from..<to]).trimmingCharacters(in: .whitespaces)
                        return piece.isEmpty ? nil : segment(from..<to, piece)
                    }
                    if !segments.isEmpty { onSegments(segments) }
                }
            } catch {
                log.error("辨識結果串流中止：\(error.localizedDescription)")
            }
        }

        try await analyzer.start(inputSequence: stream)
        log.info("辨識已啟動")
    }

    /// 餵一塊已轉好格式的音訊。
    nonisolated func feed(_ buffer: AVAudioPCMBuffer) {
        Task { await self.yield(buffer) }
    }

    private func yield(_ buffer: AVAudioPCMBuffer) {
        inputContinuation?.yield(AnalyzerInput(buffer: buffer))
    }

    func stop() async {
        inputContinuation?.finish()
        inputContinuation = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
        log.info("辨識已停止")
    }

    enum EngineError: LocalizedError {
        case notPrepared
        case noCompatibleAudioFormat
        case unsupportedLocale(String)

        var errorDescription: String? {
            switch self {
            case .notPrepared:
                "辨識器尚未初始化。"
            case .noCompatibleAudioFormat:
                "找不到相容的音訊格式。"
            case .unsupportedLocale(let id):
                "系統的語音辨識不支援 \(id)。"
            }
        }
    }
}
