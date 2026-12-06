import Foundation
import OSLog

/// 同時寫 OSLog 和一份純文字檔。
///
/// 檔案那份不是多餘的：OSLog 要有權限才讀得到，在受限的環境下
/// `log show` 會回傳空的，排查時等於瞎子摸象。
/// `~/Library/Logs/LiveCaption.log` 則是 `cat` 就能看。
///
/// 刻意不記錄辨識到的文字內容，只記事件和長度 —— 不想在使用者硬碟上
/// 留下他聽過的每一句話的逐字稿。
struct AppLog: Sendable {

    private let logger: Logger
    private let category: String

    init(_ category: String) {
        self.category = category
        self.logger = Logger(subsystem: "com.samc.livecaption", category: category)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        LogFile.shared.write(level: "INFO ", category: category, message: message)
    }

    func notice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        LogFile.shared.write(level: "NOTE ", category: category, message: message)
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        LogFile.shared.write(level: "ERROR", category: category, message: message)
    }
}

/// 單一寫入點，序列化到自己的 queue 上，避免多執行緒互相蓋寫。
final class LogFile: @unchecked Sendable {

    static let shared = LogFile()

    private let queue = DispatchQueue(label: "com.samc.livecaption.logfile")
    private let url: URL
    private let formatter: DateFormatter

    /// 超過這個大小就從頭來過，免得長期執行把磁碟吃掉。
    private let maxBytes = 2 * 1024 * 1024

    private init() {
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs", directoryHint: .isDirectory)
        url = logs.appending(path: "LiveCaption.log")

        formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"

        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        rotateIfNeeded()
        write(level: "INFO ", category: "app",
              message: "=== 啟動 \(ProcessInfo.processInfo.processIdentifier) ===")
    }

    /// 這條路徑要印給使用者看。
    var path: String { url.path }

    func write(level: String, category: String, message: String) {
        let line = "\(formatter.string(from: Date())) \(level) [\(category)] \(message)\n"
        queue.async { [url] in
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    private func rotateIfNeeded() {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if (size ?? 0) > maxBytes {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
