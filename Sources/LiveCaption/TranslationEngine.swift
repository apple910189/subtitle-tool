import Foundation
import OSLog
import Translation

/// Apple Translation framework 的包裝，離線、不計費。
///
/// **關鍵限制**：`TranslationSession` 不可以存起來事後再用。
/// SwiftUI `.translationTask` 交出來的 session 只在那個 closure 的範圍內有效，
/// 超出範圍再呼叫 `translate` 會在 framework 內部觸發 assertion failure——
/// 那是 SIGTRAP，`try?` 攔不住，整個 app 直接死。
///
/// 所以這裡設計成**工作佇列 + 消費者**：session 從頭到尾只待在 `run(with:)`
/// 的區域變數裡，外界只能丟字串進佇列，永遠碰不到 session。
actor TranslationEngine {

    struct Job: Sendable {
        let id: UUID
        let text: String
    }

    enum Readiness: Sendable, Equatable {
        /// 語言包已安裝，可以自己開 session。
        case ready
        /// 支援但還沒下載，要靠 UI 的 .translationTask 觸發系統下載提示。
        case needsDownload
        case unsupported
    }

    private let log = AppLog("translate")

    private let source: Locale.Language
    private let target: Locale.Language

    private let jobs: AsyncStream<Job>
    private let intake: AsyncStream<Job>.Continuation
    private var deliver: (@Sendable (UUID, String) -> Void)?
    private var consuming = false

    init(source: Locale.Language, target: Locale.Language) {
        self.source = source
        self.target = target
        // 丟棄積壓：即時字幕寧可少翻幾句，也不要追著幾秒前的內容跑。
        (jobs, intake) = AsyncStream<Job>.makeStream(bufferingPolicy: .bufferingNewest(8))
    }

    /// 譯文完成時怎麼送回去。
    func setDelivery(_ handler: @escaping @Sendable (UUID, String) -> Void) {
        deliver = handler
    }

    /// 查語言包狀態。這裡不建 session。
    func prepare() async -> Readiness {
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: return .ready
        case .supported: return .needsDownload
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    /// 排入一句待翻譯。呼叫端拿不到 session，也不需要等。
    nonisolated func enqueue(id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        intake.yield(Job(id: id, text: trimmed))
    }

    /// 語言包已安裝時走這條：自己開 session，全程留在這個函式裡。
    func runInstalled() async {
        let session: TranslationSession
        // .lowLatency 是 macOS 26.4 才有的；舊版用預設策略。
        if #available(macOS 26.4, *) {
            session = TranslationSession(installedSource: source,
                                         target: target,
                                         preferredStrategy: .lowLatency)
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        await run(with: session)
    }

    /// 消化佇列直到串流結束。session 只在這個區域內存在，絕不外流。
    func run(with session: TranslationSession) async {
        guard !consuming else {
            log.notice("已有消費者在跑，略過重複啟動")
            return
        }
        consuming = true
        defer { consuming = false }

        // 一定要先 prepare。語言包沒裝好就直接 translate，framework 會 trap。
        do {
            try await session.prepareTranslation()
        } catch {
            log.error("翻譯暖機失敗，這次不翻譯：\(error.localizedDescription)")
            return
        }
        log.info("翻譯就緒")

        for await job in jobs {
            do {
                let response = try await session.translate(job.text)
                deliver?(job.id, response.targetText)
            } catch {
                log.error("翻譯失敗：\(error.localizedDescription)")
            }
        }
        log.info("翻譯佇列結束")
    }

    /// 結束佇列，讓 run 的迴圈收尾。
    func shutdown() {
        intake.finish()
        deliver = nil
    }
}
