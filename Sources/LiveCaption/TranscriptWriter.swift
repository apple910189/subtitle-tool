import Foundation

/// 把每一句定稿字幕寫成逐字稿檔案，放在 ~/Documents/LiveCaption/。
///
/// 跟 AppLog 刻意分開：AppLog 是診斷用、只記事件和長度；這裡記的是
/// 實際聽到的內容，是使用者要的產物，所以放在看得到的地方而不是
/// Library/Logs。
///
/// 採「整個檔案重寫」而不是 append，因為譯文比原文晚到——append 的話
/// 譯文可能插在下一句原文後面，順序就亂了。一小時的字幕大約幾十 KB，
/// 每秒重寫一次的成本遠低於維護一套排序緩衝的複雜度。
final class TranscriptWriter: @unchecked Sendable {

    /// 一個段落：原文由多個辨識片段接成，譯文同樣接起來（沒開翻譯時是 nil）。
    struct Paragraph: Sendable {
        let original: String
        let translated: String?
    }

    private let log = AppLog("transcript")
    private let queue = DispatchQueue(label: "com.samc.livecaption.transcript")
    private let header: String

    let fileURL: URL

    /// 逐字稿資料夾，選單列的「打開逐字稿資料夾」會用到。
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents/LiveCaption", directoryHint: .isDirectory)
    }

    init(startedAt: Date, sourceLanguage: String, targetLanguage: String?) throws {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let readable = DateFormatter()
        readable.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appending(path: "逐字稿-\(stamp.string(from: startedAt)).txt")

        let translation = targetLanguage.map { "翻譯成 \($0)" } ?? "未啟用翻譯"
        header = """
            # 即時字幕逐字稿
            # 開始時間：\(readable.string(from: startedAt))
            # 來源語言：\(sourceLanguage)
            # \(translation)


            """
        try header.write(to: fileURL, atomically: true, encoding: .utf8)
        log.info("逐字稿：\(fileURL.path)")
    }

    /// 用目前的完整內容覆寫檔案。
    ///
    /// 不寫時間碼：片段是依停頓切的，時間碼只會把一句話切成好幾行，
    /// 逐字稿要的是能順著讀的文章。
    func save(_ paragraphs: [Paragraph]) {
        queue.async { [header, fileURL, log] in
            var text = header
            text += Self.render(paragraphs)
            do {
                try text.write(to: fileURL, atomically: true, encoding: .utf8)
            } catch {
                log.error("逐字稿寫入失敗：\(error.localizedDescription)")
            }
        }
    }

    /// 段落之間空一行；有譯文時原文段落後面緊接譯文段落。複製全部字幕也用這個格式。
    static func render(_ paragraphs: [Paragraph]) -> String {
        paragraphs.map { paragraph in
            if let translated = paragraph.translated {
                "\(paragraph.original)\n\(translated)\n"
            } else {
                "\(paragraph.original)\n"
            }
        }
        .joined(separator: "\n")
    }
}
