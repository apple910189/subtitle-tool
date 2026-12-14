import Foundation

/// 把辨識器的一段定稿切成短句，給逐字稿、錄音字幕與翻譯用（字幕面板仍顯示整段）。
///
/// 辨識器定稿的單位是「講者停下來」，講者一路講不停時一段可以長到三百多字元，
/// 逐字稿裡一大坨讀不完，錄音字幕一次蓋滿畫面，翻譯也常因為句子太長而失準。所以超過長度上限才切，
/// 而且切點要讀起來合理——依序找：
/// 1. 句末標點（. ? ! 。！？）：本來就是完整的句子。
/// 2. 子句標點（, ; : ， 、 ； ：）：語氣上的停頓。
/// 3. 連接詞前面（but、because、so、which、但是、因為、所以…）：新子句的開頭。
/// 4. 都沒有才找最接近中間的空格（英文）或任意字（中文）。
///
/// 每一層都只在「靠近中間」的範圍內找（左右各留 20%），切出來的兩半長度相近；
/// 不靠近中間的標點寧可不用，免得切出「um,」這種孤零零的碎片。
/// 切完兩半仍太長就各自再切，結果一定都不超過上限（或已經切不動）。
enum SentenceSplitter {

    /// 中文一個字的資訊量約等於英文一個詞，長度上限分開算。
    /// 英文 150 字元約 25 個詞，大約是影片字幕兩三行；中文 45 字也差不多。
    static func maxLength(for text: String) -> Int {
        isMostlyCJK(text) ? 45 : 150
    }

    /// 回傳切點（Character 偏移量，遞增，不含 0 和結尾）。不用切時回傳空陣列。
    static func cuts(in text: String) -> [Int] {
        let chars = Array(text)
        let limit = maxLength(for: text)
        var result: [Int] = []
        split(chars, from: 0, to: chars.count, limit: limit, into: &result)
        return result.sorted()
    }

    /// 方便用：直接回傳切好、去掉頭尾空白的片段。
    static func pieces(of text: String) -> [String] {
        let chars = Array(text)
        let bounds = [0] + cuts(in: text) + [chars.count]
        return zip(bounds, bounds.dropFirst())
            .map { String(chars[$0..<$1]).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 把切開的句子（或各句譯文）接回一段：兩邊都是中文時直接接，其他情況補一個空白。
    static func join(_ parts: [String]) -> String {
        var text = ""
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            if let last = text.unicodeScalars.last, let first = part.unicodeScalars.first,
               !(isCJK(last) && isCJK(first)) {
                text += " "
            }
            text += part
        }
        return text
    }

    // MARK: - 內部

    private static func split(_ chars: [Character], from start: Int, to end: Int,
                              limit: Int, into result: inout [Int]) {
        guard end - start > limit, let cut = bestCut(chars, from: start, to: end) else { return }
        result.append(cut)
        split(chars, from: start, to: cut, limit: limit, into: &result)
        split(chars, from: cut, to: end, limit: limit, into: &result)
    }

    /// 在 [start, end) 中間 60% 的範圍內，依優先順序找最接近正中間的切點。
    private static func bestCut(_ chars: [Character], from start: Int, to end: Int) -> Int? {
        let length = end - start
        let low = start + length / 5
        let high = end - length / 5
        guard low < high else { return nil }
        let middle = start + length / 2

        let tiers: [(Int) -> Bool] = [
            { endsSentence(chars, at: $0) },
            { endsClause(chars, at: $0) },
            { startsConjunction(chars, at: $0) },
            { isWordBoundary(chars, at: $0) },
        ]
        for tier in tiers {
            let candidates = (low...high).filter(tier)
            if let best = candidates.min(by: { abs($0 - middle) < abs($1 - middle) }) {
                return best
            }
        }
        return nil
    }

    // 切點 i 表示新片段從 chars[i] 開始；判斷看的是 i 前面那個字（標點）或 i 開始的詞（連接詞）。

    private static let sentenceEnds: Set<Character> = [".", "?", "!", "。", "？", "！", "…"]
    private static let clauseEnds: Set<Character> = [",", ";", ":", "，", "、", "；", "："]

    /// 標點後面要接空白（英文）或直接接字（中文），才算真的句末——
    /// 排除 "3.5"、"U.S." 這種標點夾在字中間的情況。
    private static func endsSentence(_ chars: [Character], at i: Int) -> Bool {
        guard i > 0, i < chars.count else { return false }
        return punctuationBefore(chars, at: i, in: sentenceEnds)
    }

    private static func endsClause(_ chars: [Character], at i: Int) -> Bool {
        guard i > 0, i < chars.count else { return false }
        return punctuationBefore(chars, at: i, in: clauseEnds)
    }

    private static func punctuationBefore(_ chars: [Character], at i: Int, in set: Set<Character>) -> Bool {
        let previous = chars[i - 1]
        if previous.isWhitespace {
            // 英文：切在標點後的空白之後，新片段不會以空白開頭。
            return i >= 2 && set.contains(chars[i - 2]) && !chars[i].isWhitespace
        }
        // 中文標點後面直接接字，不用空白。
        return set.contains(previous) && isCJK(previous) && !chars[i].isWhitespace
    }

    /// 英文連接詞要在詞首（前面是空白）；中文直接比對。
    /// 只收開啟新子句的詞——"and" 不收，它常常只是連接兩個名詞（"Iran and Iraq"），切下去反而斷在半句。
    private static let latinConjunctions = [
        "but", "because", "so", "which", "when", "while", "although", "though",
        "if", "unless", "whereas", "where", "until", "since", "and then", "or else",
    ]
    private static let cjkConjunctions = [
        "但是", "可是", "不過", "因為", "所以", "因此", "然後", "而且", "如果", "雖然",
        "然而", "於是", "接著", "另外", "其實", "只是",
    ]

    private static func startsConjunction(_ chars: [Character], at i: Int) -> Bool {
        guard i > 0, i < chars.count else { return false }
        if chars[i - 1].isWhitespace {
            let rest = String(chars[i..<min(chars.count, i + 12)]).lowercased()
            return latinConjunctions.contains { word in
                rest.hasPrefix(word + " ") || rest.hasPrefix(word + ",")
            }
        }
        guard isCJK(chars[i - 1]) else { return false }
        let rest = String(chars[i..<min(chars.count, i + 2)])
        return cjkConjunctions.contains(rest)
    }

    /// 最後手段：英文切在空白後（不切斷單字），中文任何兩個字之間都行。
    private static func isWordBoundary(_ chars: [Character], at i: Int) -> Bool {
        guard i > 0, i < chars.count else { return false }
        if chars[i - 1].isWhitespace { return !chars[i].isWhitespace }
        return isCJK(chars[i - 1]) && isCJK(chars[i])
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.first.map(isCJK) ?? false
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FFFF: true
        default: false
        }
    }

    private static func isMostlyCJK(_ text: String) -> Bool {
        let cjk = text.unicodeScalars.filter(isCJK).count
        return cjk * 3 >= text.count
    }
}
