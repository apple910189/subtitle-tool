import Foundation
import FoundationModels

/// 決定逐字稿在哪裡分段。
///
/// 辨識器吐出的片段是依停頓切的，常常切在句子中間（「我們要用一臺電腦同開」／
/// 「32個虛擬機」），一片段一行讀起來很破碎。所以逐字稿把片段接成連續文字，
/// 再依內容在「話題轉換」的地方分段。
///
/// 為什麼只在片段邊界分段、不讓模型自由斷句：
/// - 模型只回傳編號，不碰原文，不會有改字、漏字、幻覺的風險。
/// - 譯文是一個片段對一段譯文，段落邊界對齊片段，譯文才能跟著分到同一段。
///
/// 用系統內建的裝置端模型（Apple Intelligence），離線、不計費。
/// 沒開 Apple Intelligence、語言不支援或模型出錯時，退回依標點和長度的規則分段，
/// 至少不會變成一整坨。
actor Paragrapher {

    @Generable
    struct Breaks {
        @Guide(description: "Numbers of the fragments that begin a new paragraph, ascending. Never include fragment 1. Empty if no fragment clearly starts a new topic.")
        var newParagraphStarts: [Int]
    }

    struct Fragment: Sendable {
        let text: String
        /// 跟上一片段之間的停頓秒數；舊逐字稿或量不到時是 nil。
        var pauseBefore: TimeInterval?
    }

    /// 停這麼久以上才在提示裡標出來、規則分段才當成換段的訊號。
    /// 辨識器本身就是在停頓處切片段，一般斷句的停頓在 0.5 秒上下。
    private static let longPause: TimeInterval = 1.2

    private let log = AppLog("paragraph")

    private static let instructions = """
        You format a speech-recognition transcript into readable paragraphs.
        The transcript is given as numbered fragments. Fragment boundaries come from pauses \
        and often fall in the middle of a sentence.
        Pick the fragments that should begin a new paragraph: where the speaker moves on to \
        a new point, topic, example or step, and the fragment starts a new sentence.
        Some fragments are marked with the pause before them; a long pause often means the \
        speaker finished one point and is starting the next.
        Never break in the middle of a sentence. A paragraph usually spans several fragments.
        Only answer with fragment numbers. Do not rewrite the text.
        """

    /// 回傳哪些片段（0 起算的索引，必定 ≥ 1）是新段落的開頭。
    func breaks(in fragments: [Fragment]) async -> [Int] {
        guard fragments.count >= 2 else { return [] }
        let script = Script.of(fragments.map(\.text).joined())

        var result: [Int] = []
        if SystemLanguageModel.default.isAvailable {
            do {
                result = try await askModel(fragments)
            } catch {
                log.notice("模型分段失敗，改用規則：\(error.localizedDescription)")
                return Self.ruleBreaks(fragments, script: script)
            }
        } else {
            return Self.ruleBreaks(fragments, script: script)
        }

        // 模型說不用分，但這段已經太長：強制照長度切，免得整場變一段。
        let total = fragments.reduce(0) { $0 + $1.text.count }
        if result.isEmpty, total >= script.maxLength {
            return Self.ruleBreaks(fragments, script: script)
        }
        return result
    }

    private func askModel(_ fragments: [Fragment]) async throws -> [Int] {
        // 每次開新的 session：前文不需要，而且累積上下文會撐爆 4K 的視窗。
        let session = LanguageModelSession(instructions: Self.instructions)
        let numbered = fragments.enumerated()
            .map { offset, fragment in
                var line = "[\(offset + 1)] "
                if let pause = fragment.pauseBefore, pause >= Self.longPause {
                    line += String(format: "(pause %.1fs) ", pause)
                }
                return line + fragment.text.trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: "\n")
        let response = try await session.respond(
            to: "Fragments:\n\(numbered)",
            generating: Breaks.self,
            options: GenerationOptions(samplingMode: .greedy)
        )
        // 模型回的是 1 起算的編號，轉成索引並丟掉不合理的值。
        let indices = Set(response.content.newParagraphStarts.map { $0 - 1 })
            .filter { $0 >= 1 && $0 < fragments.count }
            .sorted()
        log.info("模型分段：\(fragments.count) 片段 → \(indices.count) 個段落起點")
        return indices
    }

    // MARK: - 規則分段（備援）

    /// 段落累積到一定長度、而且上一個片段以句末標點結束或停頓很久，就換段；
    /// 停得特別久（兩倍門檻）時長度只要一半就換；長到上限則直接換段。
    ///
    /// 停頓之所以重要：中文辨識結果常常整段沒有標點，只靠標點的話幾乎都要等到長度上限才切。
    static func ruleBreaks(_ fragments: [Fragment], script: Script) -> [Int] {
        var breaks: [Int] = []
        var length = 0
        for (index, fragment) in fragments.enumerated() {
            if index > 0 {
                let endsSentence = fragments[index - 1].text
                    .trimmingCharacters(in: .whitespaces)
                    .last.map { "。！？!?.…".contains($0) } ?? false
                let pause = fragment.pauseBefore ?? 0
                let isLongPause = pause >= Self.longPause
                let isVeryLongPause = pause >= Self.longPause * 2
                if ((endsSentence || isLongPause) && length >= script.minLength)
                    || (isVeryLongPause && length >= script.minLength / 2)
                    || length >= script.maxLength {
                    breaks.append(index)
                    length = 0
                }
            }
            length += fragment.text.count
        }
        return breaks
    }

    /// 中文一個字的資訊量約等於英文一個詞，段落長度門檻要分開算。
    enum Script {
        case cjk
        case latin

        static func of(_ text: String) -> Script {
            let cjk = text.unicodeScalars.filter(TranscriptText.isCJK).count
            return cjk * 3 >= text.count ? .cjk : .latin
        }

        var minLength: Int { self == .cjk ? 120 : 400 }
        var maxLength: Int { self == .cjk ? 350 : 1000 }
    }
}

/// 把片段接回連續文字。
enum TranscriptText {

    /// 兩邊都是中文時直接接；其他情況補一個空白——英文才不會黏成 "showWelcome"，
    /// 中英交界也跟辨識器自己的寫法一致（「同開 32個」）。
    static func join(_ fragments: [String]) -> String {
        var text = ""
        for raw in fragments {
            let fragment = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty else { continue }
            if let last = text.unicodeScalars.last,
               let first = fragment.unicodeScalars.first,
               !(isCJK(last) && isCJK(first)) {
                text += " "
            }
            text += fragment
        }
        return text
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FFFF: true
        default: false
        }
    }
}
