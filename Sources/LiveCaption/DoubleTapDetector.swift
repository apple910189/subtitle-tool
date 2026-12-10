import AppKit

/// 隱藏／顯示字幕的快捷鍵：連按兩下哪個修飾鍵。存在 UserDefaults，設定視窗可改。
enum ToggleShortcut: String, CaseIterable, Identifiable {
    case off, command, option, control, shift

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "關閉"
        case .command: "連按兩下 ⌘"
        case .option: "連按兩下 ⌥"
        case .control: "連按兩下 ⌃"
        case .shift: "連按兩下 ⇧"
        }
    }

    var flag: CGEventFlags? {
        switch self {
        case .off: nil
        case .command: .maskCommand
        case .option: .maskAlternate
        case .control: .maskControl
        case .shift: .maskShift
        }
    }
}

/// 偵測「連按兩下某個修飾鍵」（預設 ⌘），用來在任何 app（包括全螢幕影片）裡隱藏／顯示字幕。
///
/// 為什麼用輪詢而不是事件監聽：
/// - `RegisterEventHotKey` 只能註冊「修飾鍵＋一般鍵」，單獨的 ⌘ 註冊不了。
/// - `NSEvent.addGlobalMonitorForEvents(.flagsChanged)` 與 CGEventTap 都屬於鍵盤監聽，
///   要使用者到系統設定開「輔助使用」或「輸入監控」權限。
/// - `CGEventSource.flagsState` 只讀「現在哪些修飾鍵按著」、`secondsSinceLastEventType`
///   只讀「多久沒有某類事件」，兩者都不需要權限，也讀不到使用者打了什麼字。
///
/// 每 20 毫秒看一次修飾鍵；一般人點一下 ⌘ 至少 50 毫秒，取樣得到。
@MainActor
final class DoubleTapDetector {
    /// 按住超過這個時間就不算「點一下」（例如按著 ⌘ 在想要按什麼）。
    private let maxHold: TimeInterval = 0.3
    /// 兩次放開之間要在這個時間內，才算連按兩下。
    private let maxInterval: TimeInterval = 0.45

    private let onDoubleTap: () -> Void
    /// 要偵測哪個修飾鍵；.off 時停止輪詢、放掉防 App Nap 的 activity。
    var shortcut: ToggleShortcut = .command {
        didSet {
            pressedAt = nil
            lastTapAt = nil
            if shortcut == .off { stop() } else { start() }
        }
    }
    private var timer: Timer?
    /// 防止 App Nap 的 activity。實測（v0.1.45）：在全螢幕影片上、或字幕被快捷鍵藏起來時，
    /// app 沒有任何看得到的視窗，系統讓它進入 App Nap，計時器被延到好幾秒才跑一次，
    /// 連按兩下完全抓不到，記錄檔裡一分多鐘沒有任何「快捷鍵」紀錄。
    /// 用 .userInitiatedAllowingIdleSystemSleep：不准 nap，但不妨礙系統閒置睡眠。
    private var activity: NSObjectProtocol?
    /// 這一次修飾鍵按下的時間；nil 表示沒按著。（以下註解以 ⌘ 為例，其他修飾鍵同理。）
    private var pressedAt: TimeInterval?
    /// 這一次按著 ⌘ 的過程中，有沒有混進其他修飾鍵（⌘⇧、⌘⌥ 之類的組合不算）。
    private var pressIsClean = false
    /// 上一次乾淨的「點一下 ⌘」放開的時間。
    private var lastTapAt: TimeInterval?

    init(onDoubleTap: @escaping () -> Void) {
        self.onDoubleTap = onDoubleTap
    }

    func start() {
        guard timer == nil, shortcut != .off else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "偵測連按兩下修飾鍵（隱藏／顯示字幕）"
        )
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // 不給容許誤差：系統會為了省電把計時器合併延後，延太多就抓不到快速的點按。
        timer.tolerance = 0
        // .common：選單打開、拖曳中也要繼續偵測。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func poll() {
        guard let target = shortcut.flag else { return }
        let all: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let down = flags.contains(target)
        let others = !flags.intersection(all.subtracting(target)).isEmpty
        let now = ProcessInfo.processInfo.systemUptime

        if down {
            if pressedAt == nil {
                pressedAt = now
                pressIsClean = !others
            } else if others {
                pressIsClean = false
            }
            return
        }

        // ⌘ 沒按著。剛放開的話判斷這次算不算「點一下」。
        guard let pressed = pressedAt else { return }
        pressedAt = nil
        let held = now - pressed
        // 按著 ⌘ 期間按了別的鍵（⌘C、⌘Tab）或點了滑鼠（⌘ 點擊），就是在用快捷鍵，不算。
        // 往回推的時間多加 0.02 秒，涵蓋輪詢間隔內、⌘ 剛按下就接著按的鍵。
        let usedAsModifier = sinceLastInput() < held + 0.02
        guard pressIsClean, held < maxHold, !usedAsModifier else {
            lastTapAt = nil
            return
        }
        if let last = lastTapAt, now - last < maxInterval {
            lastTapAt = nil
            onDoubleTap()
        } else {
            lastTapAt = now
        }
    }

    /// 最近一次按鍵或滑鼠按下距今幾秒。
    private func sinceLastInput() -> TimeInterval {
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
    }
}
