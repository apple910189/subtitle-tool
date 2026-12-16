import Foundation

/// 把每一句定稿字幕寫成逐字稿檔案，放在 iCloud 雲碟的 LiveCaption/recording/
/// （沒開 iCloud 雲碟時退回 ~/Documents/LiveCaption/）。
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

    /// 檔案位置。使用者在命名泡泡裡改名後會變，所以只在 queue 上讀寫：
    /// 存檔也在 queue 上，改名和存檔才不會交錯（存到舊路徑又生出一份舊檔）。
    private var currentURL: URL
    var fileURL: URL { queue.sync { currentURL } }

    /// 使用者在設定裡自選的資料夾路徑（UserDefaults）。不放進 iCloud 同步的鍵：
    /// 路徑是每台 Mac 自己的，另一台可能沒有同一個資料夾。
    static let customFolderKey = "transcriptFolderPath"

    /// 逐字稿資料夾（錄音與字幕檔也放這裡），選單列的「打開逐字稿資料夾」會用到。
    /// 設定裡選了資料夾就用那個，否則用預設（`defaultFolder`）。
    /// 每次開始逐字稿／錄音時才讀，所以設定改了從下一份開始生效，進行中的檔案不會被搬走。
    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: customFolderKey), !path.isEmpty {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return defaultFolder
    }

    /// 預設資料夾。
    ///
    /// 放 iCloud 雲碟是為了換台 Mac 也看得到逐字稿與錄音，跟設定同步一樣直接寫雲碟資料夾
    /// （理由見 SettingsSync）。子資料夾用 recording：使用者原本就手動建了這個資料夾放逐字稿
    /// 和錄音，也跟同層的 settings.plist 分開。沒開 iCloud 雲碟時雲碟根目錄不存在，
    /// 不能自己建（建了也不會同步），所以退回原本的 ~/Documents/LiveCaption。
    static var defaultFolder: URL {
        let cloudRoot = SettingsSync.cloudRoot
        if FileManager.default.fileExists(atPath: cloudRoot.path) {
            return cloudRoot.appending(path: "LiveCaption/recording", directoryHint: .isDirectory)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents/LiveCaption", directoryHint: .isDirectory)
    }

    /// settings 只描述剛開始時的語言與翻譯；中途切換時由 CaptionController 在內文插說明行。
    init(startedAt: Date, settings: String) throws {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let readable = DateFormatter()
        readable.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appending(path: "逐字稿-\(stamp.string(from: startedAt)).txt")
        currentURL = fileURL

        header = """
            # 即時字幕逐字稿
            # 開始時間：\(readable.string(from: startedAt))
            # 開始時：\(settings)


            """
        try header.write(to: fileURL, atomically: true, encoding: .utf8)
        log.info("逐字稿：\(fileURL.path)")
    }

    /// 用目前的完整內容覆寫檔案。
    ///
    /// 不寫時間碼：片段是依停頓切的，時間碼只會把一句話切成好幾行，
    /// 逐字稿要的是能順著讀的文章。
    func save(_ paragraphs: [Paragraph]) {
        queue.async { [self] in
            var text = header
            text += Self.render(paragraphs)
            do {
                try text.write(to: currentURL, atomically: true, encoding: .utf8)
            } catch {
                log.error("逐字稿寫入失敗：\(error.localizedDescription)")
            }
        }
    }

    /// 改名成「name.txt」，留在同一個資料夾。回傳改完的位置（失敗就是原本的）。
    /// 同名檔案已存在時由呼叫端先挑好不重複的名字。
    func rename(to name: String) -> URL {
        queue.sync {
            let target = currentURL.deletingLastPathComponent().appending(path: "\(name).txt")
            guard target != currentURL else { return currentURL }
            do {
                try FileManager.default.moveItem(at: currentURL, to: target)
                log.info("逐字稿改名：\(target.lastPathComponent)")
                currentURL = target
            } catch {
                log.error("逐字稿改名失敗：\(error.localizedDescription)")
            }
            return currentURL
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
