import CoreGraphics
import Foundation

/// 問系統「現在在哪個桌面、它是不是全螢幕」。
///
/// macOS 沒有公開 API 能做到，這裡用 SkyLight／CoreGraphics 的私有函式（CGS*），
/// 用 dlsym 動態取得：找不到（未來系統改掉）時回傳 nil，呼叫端退回「每個桌面都顯示」。
/// 試過的公開替代方案都不可靠：
/// - 用視窗大小猜全螢幕：有瀏海的螢幕上，全螢幕視窗跟放大的一般視窗一樣大。
/// - 找 WindowManager 的「Fullscreen Backdrop」視窗：一般桌面也可能有。
/// 這是自用工具、不上 App Store，私有 API 的風險可以接受。
enum Spaces {
    struct Info {
        let id: UInt64
        let isFullScreen: Bool
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias GetActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let handle = dlopen(
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW
    )
    private static let connection: Int32? = {
        guard let symbol = dlsym(handle, "CGSMainConnectionID") else { return nil }
        return unsafeBitCast(symbol, to: MainConnection.self)()
    }()
    private static let getActive: GetActiveSpace? = dlsym(handle, "CGSGetActiveSpace")
        .map { unsafeBitCast($0, to: GetActiveSpace.self) }
    private static let copySpaces: CopyManagedDisplaySpaces? = dlsym(handle, "CGSCopyManagedDisplaySpaces")
        .map { unsafeBitCast($0, to: CopyManagedDisplaySpaces.self) }

    /// 目前作用中的桌面。
    static var active: UInt64? {
        guard let connection, let getActive else { return nil }
        let id = getActive(connection)
        return id == 0 ? nil : id
    }

    /// 所有螢幕上的所有桌面。type 4 是 app 全螢幕（實測），0 是一般桌面。
    static func all() -> [Info]? {
        guard let connection, let copySpaces,
              let displays = copySpaces(connection)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        return displays.flatMap { display in
            (display["Spaces"] as? [[String: Any]] ?? []).compactMap { space in
                guard let id = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { return nil }
                return Info(id: id, isFullScreen: (space["type"] as? NSNumber)?.intValue == 4)
            }
        }
    }
}
