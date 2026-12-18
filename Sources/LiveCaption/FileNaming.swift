import Foundation

/// 逐字稿與錄音的命名規則（使用者在命名泡泡裡打的名字 → 檔名）。
///
/// 抽成只依賴 Foundation 的獨立檔案，是為了能單獨編譯測試
/// （`swiftc FileNaming.swift 測試檔.swift`），不用把整個 app 拉進來。
enum FileNaming {

    /// 名稱本身最多幾個 UTF-8 bytes（一個中文字 3 bytes，約 76 個中文字）。
    ///
    /// iCloud 雲碟的檔名上限是 255 bytes。本機 APFS 收得下更長的名字，所以改名、寫檔當下
    /// 都不會出錯；但 iCloud 同步時會把檔名截短改掉，app 還記著原本的長名字，之後每存一次
    /// 就在原路徑生出一份新檔，iCloud 又把它截短再加上「 2」「 3」……，一份逐字稿變成上百份
    /// （2026-12-18 實際發生：名稱 256 bytes，35 分鐘生出 103 份）。
    /// 名稱之後還會被加上「逐字稿-」前綴（10 bytes）、「 2」流水號、副檔名，下游整理逐字稿的
    /// 工具也會接「-繁體重點整理.txt」這類字尾，所以只給名稱 230 bytes，留 25 bytes 給它們。
    static let maxNameBytes = 230

    /// 從 YouTube 等網頁複製的標題常夾著看不見的字元。留在檔名裡肉眼看不出來，
    /// 搜尋、比對檔名時卻會對不上，所以直接拿掉。
    /// 零寬連接符（U+200D）不在這裡：它是組合 emoji（👨‍👩‍👧）的一部分。
    private static let invisibleScalars: Set<Unicode.Scalar> = ["\u{200B}", "\u{FEFF}", "\u{2060}"]

    /// 檔名不能有 /（路徑分隔）和 :（Finder 顯示成 /），開頭的 . 會變成隱藏檔案或資料夾；
    /// 太長的截到 `maxNameBytes`。清完是空的就用 `fallback`。
    static func sanitized(_ raw: String, fallback: String) -> String {
        var name = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !invisibleScalars.contains($0) }))
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        // 截短後再修一次尾巴：從空白處截斷的話，檔名結尾會留一個看不見的空白。
        name = truncated(name, maxBytes: maxNameBytes).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? fallback : name
    }

    /// 截到不超過 `maxBytes` 個 UTF-8 bytes。以字元（grapheme）為單位截，
    /// emoji 或組合字不會被切成半個、變成亂碼。
    static func truncated(_ name: String, maxBytes: Int) -> String {
        guard name.utf8.count > maxBytes else { return name }
        var result = ""
        var bytes = 0
        for character in name {
            let size = character.utf8.count
            if bytes + size > maxBytes { break }
            result.append(character)
            bytes += size
        }
        return result
    }
}
