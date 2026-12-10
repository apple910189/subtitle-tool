import AppKit
import Carbon.HIToolbox

/// 隱藏／顯示字幕的快捷鍵。設定視窗「錄製」時使用者按什麼就存什麼，三種形式都收：
/// - `.key`：修飾鍵＋一般鍵（例如 ⌃H）。用系統的 `RegisterEventHotKey`，按鍵會被吃掉，
///   不會再傳給影片播放器或其他 app。
/// - `.chord`：同時按兩個以上修飾鍵再放開（例如 ⌃⌥）。
/// - `.doubleTap`：同一個修飾鍵連按兩下（例如 ⌘⌘）。
/// 後兩種系統沒有 API 可以註冊，靠 `ModifierGestureDetector` 輪詢修飾鍵狀態。
struct ToggleShortcut: Codable, Equatable {
    enum Kind: String, Codable { case off, key, chord, doubleTap }

    var kind: Kind
    /// 用到的修飾鍵（`CGEventFlags` 的 rawValue，只含 ⌘⌥⌃⇧）。
    var modifiers: UInt64
    /// `.key` 用：實體按鍵代碼與顯示用的名稱。
    var keyCode: UInt16 = 0
    var keyName: String = ""

    static let off = ToggleShortcut(kind: .off, modifiers: 0)
    /// 隱藏／顯示的預設：連按兩下 ⌘。
    static let standard = ToggleShortcut(kind: .doubleTap, modifiers: CGEventFlags.maskCommand.rawValue)
    /// 開關設定的預設：⌥/。
    static let settingsDefault = ToggleShortcut(kind: .key, modifiers: CGEventFlags.maskAlternate.rawValue,
                                                keyCode: UInt16(kVK_ANSI_Slash), keyName: "/")

    var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }

    /// 是不是同一組按鍵（不看顯示名稱）。錄製時用來擋掉跟另一個動作重複的組合。
    func sameKeys(as other: ToggleShortcut) -> Bool {
        kind != .off && kind == other.kind && modifiers == other.modifiers
            && (kind != .key || keyCode == other.keyCode)
    }

    var label: String {
        switch kind {
        case .off: "未設定"
        case .key: Self.symbols(flags) + keyName
        case .chord: Self.symbols(flags) + "（一起按）"
        case .doubleTap: Self.symbols(flags) + Self.symbols(flags) + "（連按兩下）"
        }
    }

    /// 只算這四個修飾鍵；Fn、Caps Lock 不算，否則開著大寫鎖定就永遠不會「全部放開」。
    static let watched: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// 照 macOS 選單的慣例順序 ⌃⌥⇧⌘ 排。
    static func symbols(_ flags: CGEventFlags) -> String {
        var text = ""
        if flags.contains(.maskControl) { text += "⌃" }
        if flags.contains(.maskAlternate) { text += "⌥" }
        if flags.contains(.maskShift) { text += "⇧" }
        if flags.contains(.maskCommand) { text += "⌘" }
        return text
    }

    /// 舊版（v0.1.45–0.1.47）只存「連按兩下哪個修飾鍵」的字串，讀進來轉成新格式。
    static func migrate(_ old: String) -> ToggleShortcut? {
        let flag: CGEventFlags? = switch old {
        case "command": .maskCommand
        case "option": .maskAlternate
        case "control": .maskControl
        case "shift": .maskShift
        default: nil
        }
        if old == "off" { return .off }
        return flag.map { ToggleShortcut(kind: .doubleTap, modifiers: $0.rawValue) }
    }

    /// 按鍵名稱。用實體按鍵代碼查表，不用事件的字元：注音輸入法下 H 會變成「ㄘ」、
    /// 按著 ⌥ 會變成特殊符號，顯示出來看不懂。表裡沒有的才退回事件字元。
    static func keyName(keyCode: UInt16, characters: String?) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
            kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
            kVK_ANSI_9: "9", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
            kVK_ANSI_RightBracket: "]", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
            kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        ]
        return special[Int(keyCode)] ?? characters?.uppercased() ?? "#\(keyCode)"
    }
}

/// 修飾鍵手勢：連按兩下單一修飾鍵，或同時按幾個修飾鍵再放開。
enum ModifierGesture {
    case doubleTap(CGEventFlags)
    case chord(CGEventFlags)
}

/// 偵測修飾鍵手勢。
///
/// 為什麼用輪詢而不是事件監聽：
/// - `RegisterEventHotKey` 只能註冊「修飾鍵＋一般鍵」，單獨的修飾鍵註冊不了。
/// - `NSEvent.addGlobalMonitorForEvents(.flagsChanged)` 與 CGEventTap 都屬於鍵盤監聽，
///   要使用者到系統設定開「輔助使用」或「輸入監控」權限。
/// - `CGEventSource.flagsState` 只讀「現在哪些修飾鍵按著」、`secondsSinceLastEventType`
///   只讀「多久沒有某類事件」，兩者都不需要權限，也讀不到使用者打了什麼字。
///
/// 每 20 毫秒看一次；一般人點一下修飾鍵至少 50 毫秒，取樣得到。
/// 以「從所有修飾鍵放開，到又全部放開」為一輪，看這一輪按過哪些修飾鍵、按了多久、
/// 中間有沒有按別的鍵或滑鼠（有就是在用 ⌘C、⌘點擊這類組合，不算手勢）。
@MainActor
final class ModifierGestureDetector {
    /// 單一修飾鍵按住超過這個時間就不算「點一下」（例如按著 ⌘ 在想要按什麼）。
    private let maxTapHold: TimeInterval = 0.3
    /// 兩次點按放開之間要在這個時間內，才算連按兩下。
    private let maxTapInterval: TimeInterval = 0.45
    /// 一起按的修飾鍵按住超過這個時間就不算（可能只是按著在想事情）。
    private let maxChordHold: TimeInterval = 1.5

    var onGesture: ((ModifierGesture) -> Void)?
    private var timer: Timer?
    /// 防止 App Nap 的 activity。實測（v0.1.45）：在全螢幕影片上、或字幕被快捷鍵藏起來時，
    /// app 沒有任何看得到的視窗，系統讓它進入 App Nap，計時器被延到好幾秒才跑一次，
    /// 連按兩下完全抓不到。用 .userInitiatedAllowingIdleSystemSleep：不准 nap，但不妨礙系統閒置睡眠。
    private var activity: NSObjectProtocol?

    /// 這一輪開始（第一個修飾鍵按下）的時間；nil 表示目前沒有修飾鍵按著。
    private var roundStart: TimeInterval?
    /// 這一輪按過的所有修飾鍵。
    private var roundKeys: CGEventFlags = []
    /// 上一次乾淨的單鍵點按：哪個鍵、何時放開。
    private var lastTap: (keys: CGEventFlags, at: TimeInterval)?

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "偵測修飾鍵快捷鍵（隱藏／顯示字幕）"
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

    func stop() {
        timer?.invalidate()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        roundStart = nil
        lastTap = nil
    }

    private func poll() {
        let current = CGEventSource.flagsState(.combinedSessionState)
            .intersection(ToggleShortcut.watched)
        let now = ProcessInfo.processInfo.systemUptime

        if !current.isEmpty {
            if roundStart == nil {
                roundStart = now
                roundKeys = []
            }
            roundKeys.formUnion(current)
            return
        }

        // 所有修飾鍵都放開了：結算這一輪。
        guard let start = roundStart else { return }
        roundStart = nil
        let held = now - start
        // 往回推的時間多加 0.02 秒，涵蓋輪詢間隔內、修飾鍵剛按下就接著按的鍵。
        guard sinceLastInput() >= held + 0.02 else {
            lastTap = nil
            return
        }
        if roundKeys.rawValue.nonzeroBitCount == 1 {
            guard held < maxTapHold else {
                lastTap = nil
                return
            }
            if let last = lastTap, last.keys == roundKeys, now - last.at < maxTapInterval {
                lastTap = nil
                onGesture?(.doubleTap(roundKeys))
            } else {
                lastTap = (roundKeys, now)
            }
        } else {
            lastTap = nil
            if held < maxChordHold { onGesture?(.chord(roundKeys)) }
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

/// 有快捷鍵的動作。每個動作各自一組快捷鍵，設定視窗各一列。
enum ShortcutAction: String, CaseIterable {
    case toggleOverlay, toggleSettings

    var title: String {
        switch self {
        case .toggleOverlay: "隱藏／顯示"
        case .toggleSettings: "開關設定"
        }
    }

    /// Carbon 快捷鍵的編號，回呼時靠它分辨是哪個動作。
    var hotKeyID: UInt32 {
        switch self {
        case .toggleOverlay: 1
        case .toggleSettings: 2
        }
    }
}

/// 「修飾鍵＋一般鍵」的系統快捷鍵（Carbon `RegisterEventHotKey`）。
/// 不需要任何權限，前景是哪個 app、是不是全螢幕都收得到。
@MainActor
final class GlobalHotKey {
    /// Carbon 的回呼是 C 函式指標，帶不了 closure，只好放在靜態變數；參數是快捷鍵編號。
    static var onPress: ((UInt32) -> Void)?
    private static var handlerInstalled = false
    private let id: UInt32
    private var ref: EventHotKeyRef?

    init(id: UInt32) { self.id = id }

    /// 回傳是否註冊成功；組合已被其他 app 或系統佔用時會失敗。
    func register(keyCode: UInt16, modifiers: CGEventFlags) -> Bool {
        unregister()
        Self.installHandler()
        var carbon: UInt32 = 0
        if modifiers.contains(.maskCommand) { carbon |= UInt32(cmdKey) }
        if modifiers.contains(.maskAlternate) { carbon |= UInt32(optionKey) }
        if modifiers.contains(.maskControl) { carbon |= UInt32(controlKey) }
        if modifiers.contains(.maskShift) { carbon |= UInt32(shiftKey) }
        // 簽名 'LCap'，只是讓事件可辨識。
        let hotKeyID = EventHotKeyID(signature: 0x4C43_6170, id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), carbon, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr { ref = nil }
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            // Carbon 事件在主執行緒派送。
            MainActor.assumeIsolated { GlobalHotKey.onPress?(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// 把各動作的快捷鍵與「錄製」串起來。AppDelegate 擁有一份。
@MainActor
final class ShortcutManager {
    private let detector = ModifierGestureDetector()
    private var hotKeys: [ShortcutAction: GlobalHotKey] = [:]
    private var shortcuts: [ShortcutAction: ToggleShortcut] = [:]
    private let onTrigger: (ShortcutAction) -> Void

    /// 註冊失敗（組合被佔用）的動作。設定視窗據此顯示提示。
    private(set) var failed: Set<ShortcutAction> = []
    /// 錄製中：所有快捷鍵暫停（不然按下要錄的組合就觸發了），修飾鍵手勢改交給 onRecorded。
    var onRecorded: ((ToggleShortcut) -> Void)?
    var isRecording = false {
        didSet { apply() }
    }

    init(onTrigger: @escaping (ShortcutAction) -> Void) {
        self.onTrigger = onTrigger
        for action in ShortcutAction.allCases { hotKeys[action] = GlobalHotKey(id: action.hotKeyID) }
        detector.onGesture = { [weak self] gesture in self?.handle(gesture) }
        GlobalHotKey.onPress = { [weak self] id in
            guard let self, !self.isRecording,
                  let action = ShortcutAction.allCases.first(where: { $0.hotKeyID == id }) else { return }
            self.onTrigger(action)
        }
    }

    func set(_ shortcut: ToggleShortcut, for action: ShortcutAction) {
        shortcuts[action] = shortcut
        apply()
    }

    private func apply() {
        failed = []
        for action in ShortcutAction.allCases {
            let hotKey = hotKeys[action]!
            hotKey.unregister()
            guard !isRecording, let shortcut = shortcuts[action], shortcut.kind == .key else { continue }
            if !hotKey.register(keyCode: shortcut.keyCode, modifiers: shortcut.flags) {
                failed.insert(action)
            }
        }
        // 修飾鍵手勢與錄製才需要輪詢；.key 是系統事件驅動，沒用到手勢就停掉輪詢省電。
        let usesGesture = shortcuts.values.contains { $0.kind == .chord || $0.kind == .doubleTap }
        if isRecording || usesGesture { detector.start() } else { detector.stop() }
    }

    private func handle(_ gesture: ModifierGesture) {
        let recorded: ToggleShortcut = switch gesture {
        case .doubleTap(let keys): ToggleShortcut(kind: .doubleTap, modifiers: keys.rawValue)
        case .chord(let keys): ToggleShortcut(kind: .chord, modifiers: keys.rawValue)
        }
        if isRecording {
            onRecorded?(recorded)
            return
        }
        for action in ShortcutAction.allCases where shortcuts[action] == recorded {
            onTrigger(action)
            return
        }
    }
}
