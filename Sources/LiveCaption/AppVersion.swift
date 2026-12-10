import Foundation

/// 版本號只有一個來源：bundle 的 Info.plist（tools/build_app.sh 每次原始碼有變就遞增）。
/// 用 `swift run` 直接跑裸執行檔時沒有 bundle，就顯示「開發版」。
enum AppVersion {
    static var display: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "開發版" }
        if let build = info?["CFBundleVersion"] as? String {
            return "v\(short) (\(build))"
        }
        return "v\(short)"
    }
}
