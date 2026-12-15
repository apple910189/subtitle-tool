import AppKit
import Observation
import SystemConfiguration

/// 用 iCloud 雲碟在多台 Mac 間同步設定。
///
/// 為什麼不做帳號註冊、也不用 NSUbiquitousKeyValueStore：前者要架伺服器、保管密碼；
/// 後者要付費開發者帳號的 iCloud entitlement＋provisioning profile，而 build_app.sh 是
/// ad-hoc／本機憑證簽章，拿不到。iCloud 雲碟的資料夾對沒有沙盒的 app 就是一般檔案，
/// 同一個 Apple ID 的 Mac 由系統負責搬運，等於用 Apple ID 當帳號。
///
/// 做法：把 UserDefaults 裡要同步的幾個鍵整份寫成
/// `~/Library/Mobile Documents/com~apple~CloudDocs/LiveCaption/settings.plist`。
/// 每份設定帶一個時間戳（`stamp`）：本機改了設定就蓋上現在時間、寫上雲；
/// 雲上那份的時間比本機持有的新，就整份套用。衝突時以最後改的那台為準。
@Observable
@MainActor
final class SettingsSync {
    static let shared = SettingsSync()

    /// 要同步的鍵。視窗位置不同步：每台 Mac 的螢幕配置不同，搬過去可能跑出畫面。
    /// 「登入時自動啟動」由 SMAppService 管，也是各台自己決定。
    static let syncedKeys = [
        "captionBackgroundOpacity", "captionTextOpacity", "controlPanelOpacity",
        "captionFontSize", "fadeWhenPointerAway", "fadedBackgroundOpacity", "fadedTextOpacity",
        "highlightLatest", "highlightOpacity", "bubbleMode", "bubbleCount", "bubbleOpacity",
        "pinnedOnTop", "toggleShortcutV2", "settingsShortcut",
        "captionPanelWidth", "captionPanelHeight", "sourceLanguage",
    ]

    private enum Keys {
        static let enabled = "iCloudSyncEnabled"
        /// 本機目前這份設定的時間戳：本機改設定的時間，或套用的雲端那份的時間。
        static let stamp = "settingsSyncStamp"
    }

    /// 使用者關掉同步時不讀也不寫雲端，雲上的檔案留著，再打開時以時間較新的一方為準。
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Keys.enabled)
            if enabled { syncNow() } else { status = "同步已關閉" }
        }
    }
    /// 給設定視窗顯示的一行狀態。
    private(set) var status = ""

    /// 套用了另一台 Mac 的設定後呼叫，讓 AppDelegate 把畫面上的狀態重讀一次。
    @ObservationIgnored var onRemoteApplied: (() -> Void)?

    /// 已知跟雲端一致的那份設定。UserDefaults 變動通知對任何鍵都會發（包括我們自己套用雲端時），
    /// 比對這份才分得出「使用者真的改了同步的設定」。
    @ObservationIgnored private var lastSnapshot: NSDictionary?
    @ObservationIgnored private var lastFileDate: Date?
    /// 正在把雲端那份寫進 UserDefaults。變動通知是同步發的，寫到一半（例如先寫了時間戳、
    /// 設定還是舊值）就會進來，被當成本機修改再推回雲端；兩台 Mac 會這樣來回推個不停。
    @ObservationIgnored private var isApplying = false
    @ObservationIgnored private var pushWork: DispatchWorkItem?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private let log = AppLog("sync")

    private init() {
        // 預設開：使用者要的就是「換台 Mac 設定還在」，要自己去打開反而容易忘。
        enabled = UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true
    }

    /// 雲碟資料夾。沒登入 iCloud 或沒開「iCloud 雲碟」時這個資料夾不存在。
    nonisolated static var cloudRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }
    private static var fileURL: URL {
        cloudRoot.appendingPathComponent("LiveCaption/settings.plist")
    }

    // MARK: - 啟動

    /// 開始監看本機變動與雲端檔案。在 main() 建立 AppDelegate 之前就要先 `syncNow()` 一次，
    /// OverlayState 初始化時讀到的才會是雲端最新的設定；這裡只負責之後的持續同步。
    func start() {
        // 基準：之後的變動通知跟它比，才知道同步的鍵有沒有被改。
        if lastSnapshot == nil { lastSnapshot = Self.snapshot() }
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.localDefaultsChanged() }
        }
        // 輪詢檔案修改時間而不是用 NSFilePresenter：iCloud 把別台的修改下載下來時，
        // 對沒有 ubiquity entitlement 的 app 不保證會發 presenter 回呼。5 秒一次只讀檔案屬性，很便宜。
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRemoteIfChanged() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRemoteIfChanged() }
        }
    }

    /// 讀雲端那份，比時間決定要套用雲端還是把本機推上去。
    func syncNow() {
        guard enabled else {
            status = "同步已關閉"
            return
        }
        guard FileManager.default.fileExists(atPath: Self.cloudRoot.path) else {
            status = "這台 Mac 沒有開啟 iCloud 雲碟，設定只存在本機。"
            return
        }
        let local = Self.snapshot()
        guard let remote = readRemote() else {
            // 雲上還沒有：這台是第一台，把本機設定推上去。
            lastSnapshot = local
            push(local, stamp: localStamp ?? Date())
            return
        }
        lastFileDate = Self.fileDate()
        if let localStamp, localStamp >= remote.stamp {
            lastSnapshot = local
            if local != remote.settings {
                // 本機比較新（例如改完還沒推上去 app 就結束了）。
                push(local, stamp: localStamp)
            } else {
                status = describe(remote)
            }
        } else {
            apply(remote)
        }
    }

    // MARK: - 本機 → 雲端

    private var localStamp: Date? {
        get { UserDefaults.standard.object(forKey: Keys.stamp) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Keys.stamp) }
    }

    private func localDefaultsChanged() {
        guard !isApplying else { return }
        let current = Self.snapshot()
        guard current != lastSnapshot else { return }
        lastSnapshot = current
        // 關著同步時也記下修改時間：之後再打開，使用者眼前這份比雲端新，該推上去而不是被蓋掉。
        localStamp = Date()
        guard enabled, FileManager.default.fileExists(atPath: Self.cloudRoot.path) else { return }
        // 拖滑桿時每一格都會改 UserDefaults，等停手 2 秒再寫，免得 iCloud 一直上傳。
        pushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let stamp = self.localStamp else { return }
                self.push(Self.snapshot(), stamp: stamp)
            }
        }
        pushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func push(_ settings: NSDictionary, stamp: Date) {
        let payload: [String: Any] = [
            "stamp": stamp,
            "device": Self.deviceName,
            "version": AppVersion.display,
            "settings": settings,
        ]
        do {
            try FileManager.default.createDirectory(
                at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(
                fromPropertyList: payload, format: .xml, options: 0)
            try data.write(to: Self.fileURL, options: .atomic)
            localStamp = stamp
            lastFileDate = Self.fileDate()
            status = "已同步到 iCloud（\(Self.timeText(stamp))）"
            log.info("設定已寫到 iCloud：\(settings.count) 個鍵")
        } catch {
            status = "寫入 iCloud 失敗：\(error.localizedDescription)"
            log.info("設定寫到 iCloud 失敗：\(error)")
        }
    }

    // MARK: - 雲端 → 本機

    private struct Remote {
        var stamp: Date
        var device: String
        var settings: NSDictionary
    }

    private func checkRemoteIfChanged() {
        guard enabled, let date = Self.fileDate(), date != lastFileDate else { return }
        syncNow()
    }

    private func readRemote() -> Remote? {
        // macOS 14 起被清出本機的雲碟檔案是 dataless 檔，直接讀會由系統當場下載，不用另外處理。
        guard let data = try? Data(contentsOf: Self.fileURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let stamp = plist["stamp"] as? Date,
              let settings = plist["settings"] as? [String: Any] else { return nil }
        // 只收認得的鍵：別的版本或手動改過的檔案多了鍵，也不會被寫進 UserDefaults。
        let known = settings.filter { Self.syncedKeys.contains($0.key) }
        return Remote(stamp: stamp, device: plist["device"] as? String ?? "另一台 Mac",
                      settings: known as NSDictionary)
    }

    private func apply(_ remote: Remote) {
        isApplying = true
        let defaults = UserDefaults.standard
        for key in Self.syncedKeys {
            // 雲端沒有的鍵代表那台用的是預設值，本機也清掉回到預設，兩邊才真的一致。
            defaults.set(remote.settings[key], forKey: key)
        }
        localStamp = remote.stamp
        // 用實際存進去的值當基準，而不是雲端那份字典本身，之後比對才不會因為型別細節誤判。
        lastSnapshot = Self.snapshot()
        isApplying = false
        status = describe(remote)
        log.info("套用 iCloud 上的設定（來自 \(remote.device)）")
        onRemoteApplied?()
    }

    // MARK: - 工具

    private static func snapshot() -> NSDictionary {
        let defaults = UserDefaults.standard
        var result: [String: Any] = [:]
        for key in syncedKeys {
            if let value = defaults.object(forKey: key) { result[key] = value }
        }
        return result as NSDictionary
    }

    private static func fileDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func describe(_ remote: Remote) -> String {
        let source = remote.device == Self.deviceName ? "這台 Mac" : remote.device
        return "已同步，最後一次修改來自 \(source)（\(Self.timeText(remote.stamp))）"
    }

    /// 電腦名稱（系統設定 › 一般 › 關於本機）。不用 Host.current()：它會做反查 DNS，網路慢時卡住主執行緒。
    private static var deviceName: String {
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    }

    private static func timeText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
