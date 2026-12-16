import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// 用 NSPanel 而不是 SwiftUI 的 Window，因為字幕條需要幾個 Scene API 給不到的特性：
/// 無邊框、背景透明、浮在全螢幕 app 之上、而且點它時不會把前景 app 的焦點搶走。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// 字幕視窗：滑鼠穿透只作用在這裡。
    private var panel: NSPanel!
    /// 控制面板視窗：永遠接受點擊，字幕穿透時仍然能操作。
    private var controlPanel: NSPanel!
    /// 縮小後的小圖標視窗。字幕和控制面板都收起來時，只剩它在畫面上。
    private var iconPanel: NSPanel!
    private var isCollapsed = false
    /// 設定視窗。獨立出來，往後設定變多也不會擠到控制列。
    private var settingsPanel: NSPanel!
    /// 正在用 NSOpenPanel 選逐字稿資料夾；這段期間點擊不關閉設定視窗。
    private var choosingFolder = false
    /// 設定視窗是否已經擺過位置。第一次打開時放在字幕旁邊，之後尊重使用者拖到的地方。
    private var settingsPositioned = false
    /// 按鈕提示浮窗：獨立視窗才能浮出控制列範圍、跟著滑鼠走。
    private var tooltipPanel: NSPanel!
    /// 交還鍵盤用的隱形視窗，見 surrenderKeyboard。
    private lazy var keyboardSink: NSPanel = {
        let sink = KeyablePanel(contentRect: NSRect(x: -10000, y: -10000, width: 1, height: 1),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        sink.alphaValue = 0
        sink.ignoresMouseEvents = true
        sink.hasShadow = false
        // 跨所有桌面：排到前面時才不會把使用者帶去別的桌面。
        sink.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return sink
    }()
    private var tooltipHost: NSHostingView<TooltipView>!
    /// 提示顯示時，每幀把它搬到游標上方。
    private var tooltipTimer: Timer?
    /// 隱藏按鈕在控制面板內容裡的位置（SwiftUI 座標，左上為原點）。
    private var hideButtonRect: CGRect?
    /// 錄音鈕在控制面板內容裡的位置（SwiftUI 座標，左上為原點），命名泡泡對準它。
    private var recordButtonRect: CGRect?
    /// 播放鈕的位置，逐字稿命名泡泡對準它。
    private var playButtonRect: CGRect?
    /// 命名泡泡（錄音或逐字稿）。nil 表示沒開著；每次開都建新的，輸入框才會重新取得焦點、全選預設名稱。
    private var namePrompt: NSPanel?
    private var namePromptKind: NamePromptView.Kind = .recording
    private let iconSize: CGFloat = 44
    private var statusItem: NSStatusItem!
    private let controller = CaptionController()
    /// 穿透、透明度的唯一狀態來源。控制列和選單列都改這裡，兩邊才不會不同步。
    private let overlay = OverlayState()
    private let log = AppLog("ui")

    /// 字幕面板的大小，使用者拖邊框調整，存在 UserDefaults。寬度控制列跟著用。
    private var captionWidth: CGFloat = 900
    private var captionHeight: CGFloat = 220
    private let minCaptionWidth: CGFloat = 480
    private let minCaptionHeight: CGFloat = 80
    /// 開始調整大小時的控制面板位置與字幕高度；拖曳中的位移都相對於它。
    private var resizeStart: (control: NSRect, height: CGFloat)?
    private enum SizeKeys {
        static let width = "captionPanelWidth"
        static let height = "captionPanelHeight"
    }
    /// 最新幾段泡泡＋狀態列的高度（字幕面板回報；0＝還沒量到，先用使用者拉的高度）。
    /// 跟隨最新時字幕視窗就是這麼高：透明視窗比泡泡高的話，點泡泡上方的空白會點到 app
    /// 而不是後面的影片（使用者回報）。不存檔。
    private var bubbleHeight: CGFloat = 0
    /// 使用者往上捲在看歷史：視窗暫時展開到使用者拉的高度。
    private var bubbleBrowsing = false
    /// 已排了一次「下一輪再依泡泡高度重排」，同一輪裡的多次回報合併成一次。
    private var bubbleRelayoutPending = false
    /// 控制面板的高度由 SwiftUI 內容回報（打開設定列會變高）。
    private var controlHeight: CGFloat = 36
    /// 開始拖曳時控制面板的位置；拖曳中的位移都相對於它。
    private var dragOrigin: NSPoint?
    /// 開始拖曳時小圖標的位置。
    private var iconDragOrigin: NSPoint?
    /// 輪詢游標位置，決定字幕要不要退淡。
    private var pointerTimer: Timer?
    /// layout(at:) 進行中，見該函式說明。
    private var isLayingOut = false
    /// 釘選模式的主桌面（系統的桌面編號）。
    private var homeSpace: UInt64?
    /// 跟著字幕的全螢幕桌面：從主桌面直接進入的全螢幕（例如把影片切成全螢幕）。
    /// 原本就開著的全螢幕 app（例如全螢幕的 Claude）不算，字幕不會出現在那裡。
    private var companionSpaces: Set<UInt64> = []
    /// 上一次看到的作用中桌面與所有桌面，用來判斷「剛從主桌面開出來的全螢幕」。
    private var lastActiveSpace: UInt64?
    /// 字幕視窗目前是否暫時設成跨所有桌面（只在跟隨的全螢幕裡）。
    private var joinedAllSpaces = false
    private var knownSpaces: Set<UInt64> = []
    /// 釘選模式下，目前在主桌面以外（又不是全螢幕）的桌面，字幕暫時收起來。
    private var hiddenOffHome = false
    /// 使用者用快捷鍵把字幕整個藏起來（連小圖標都不留）。這段期間任何自動顯示
    /// （切回主桌面、切換釘選）都不能把它叫出來，只有快捷鍵或使用者從選單／Dock 叫才會恢復。
    private var hiddenByShortcut = false
    private var shortcuts: ShortcutManager!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        if let width = defaults.object(forKey: SizeKeys.width) as? Double { captionWidth = width }
        if let height = defaults.object(forKey: SizeKeys.height) as? Double { captionHeight = height }
        // 一開始就裝好滾輪監聽：等第一次用到才建的話，使用者的第一次滾動會漏記。
        _ = ScrollWheelWatcher.shared
        makePanels()
        makeStatusItem()
        positionPanel()
        showPanels()
        startPointerTracking()
        installCopyShortcut()
        installSettingsDismiss()
        installNamePromptDismiss()
        installActivateOnClick()
        installSpaceSync()
        setHomeToActiveSpace(userInitiated: false)
        makeMainMenu()
        overlay.onPinnedChange = { [weak self] pinned in self?.applyPinned(pinned) }
        installToggleShortcut()
        SettingsSync.shared.onRemoteApplied = { [weak self] in self?.reloadSyncedSettings() }
        SettingsSync.shared.start()
        log.info("啟動完成 \(AppVersion.display)，記錄檔：\(LogFile.shared.path)")
        describePanel("啟動後")
    }

    /// 診斷用：把字幕視窗到底在哪、看不看得見寫進記錄。
    /// 「點了沒反應」十之八九是它早就在螢幕上，或是跑到可視範圍外了。
    private func describePanel(_ context: String) {
        let frame = panel.frame
        let control = controlPanel.frame
        let screens = NSScreen.screens.map { "\($0.frame)" }.joined(separator: " | ")
        log.info("""
            \(context)：visible=\(panel.isVisible) \
            frame=(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))) \
            控制面板=(\(Int(control.minX)),\(Int(control.minY)) \(Int(control.width))x\(Int(control.height))) \
            alpha=\(panel.alphaValue) level=\(panel.level.rawValue) \
            穿透=\(panel.ignoresMouseEvents) 螢幕=[\(screens)]
            """)
    }

    /// 另一台 Mac 改了設定、經 iCloud 套用到 UserDefaults 之後，把畫面上的狀態重讀一次。
    private func reloadSyncedSettings() {
        overlay.reloadFromDefaults()
        let defaults = UserDefaults.standard
        let width = defaults.object(forKey: SizeKeys.width) as? Double ?? Double(captionWidth)
        let height = defaults.object(forKey: SizeKeys.height) as? Double ?? Double(captionHeight)
        if CGFloat(width) != captionWidth || CGFloat(height) != captionHeight {
            captionWidth = width
            captionHeight = height
            // 控制面板底邊不動，字幕往上長，跟使用者自己拖邊框一樣。
            layout(at: controlPanel.frame.origin)
        }
        controller.reloadSourceFromDefaults()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 從 Dock、⌘Q 等任何路徑結束時，錄音中的 m4a 都要先正常關檔，否則檔案打不開。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.isRecording else { return .terminateNow }
        Task {
            await controller.stopRecording()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - 字幕視窗

    private func makeOverlayPanel(height: CGFloat, keyable: Bool = false, allSpaces: Bool = false) -> NSPanel {
        // 兩種模式：
        // - 釘選在最上層：nonactivatingPanel，點字幕不會讓正在看的影片失焦，浮在所有 app 上。
        // - 沒釘選：一般視窗，點了 app 就變成作用中。前後順序、切換桌面、指揮中心全交給系統，
        //   不再自己模擬（之前模擬過，總有沒照顧到的情況：切回桌面會閃、被蓋住的字幕會跳上來）。
        // 提示浮窗永遠是 nonactivating，它不該影響焦點。
        let nonactivating = allSpaces || overlay.pinnedOnTop
        let panel = (keyable ? CaptionPanel.self : NSPanel.self).init(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: height),
            styleMask: nonactivating ? [.borderless, .nonactivatingPanel] : [.borderless],
            backing: .buffered,
            defer: false
        )
        // 切換模式時舊視窗會被換掉；由 ARC 管記憶體，不讓 close 再多釋放一次。
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = allSpaces || overlay.pinnedOnTop ? .statusBar : .normal
        panel.collectionBehavior = allSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            : windowBehavior
        panel.hidesOnDeactivate = false
        // 一定要明確設成 false：沒設過時系統用預設行為，透明視窗上透明（或很淡）的地方會讓滑鼠穿透。
        // 字幕沒有面板底框，等於整個字幕都穿透、滾輪也收不到，要切一次穿透開關（明確設值）才正常。
        panel.ignoresMouseEvents = false
        return panel
    }

    /// 平常只待在一個桌面（使用者不要字幕跟著切換桌面），.managed 讓它出現在指揮中心、
    /// 可以拖到別的桌面。釘選時進入跟隨的全螢幕才暫時改成跨桌面，見 setJoinAllSpaces。
    private var windowBehavior: NSWindow.CollectionBehavior { [.managed, .fullScreenAuxiliary] }

    private func makePanels() {
        panel = makeOverlayPanel(height: captionHeight, keyable: true)
        controlPanel = makeOverlayPanel(height: controlHeight)

        let actions = PanelActions(
            recenter: { [weak self] in self?.recenter() },
            revealTranscripts: { [weak self] in self?.revealTranscripts() },
            revealLog: { [weak self] in self?.revealLog() },
            toggleSettings: { [weak self] in self?.toggleSettings() },
            quit: { [weak self] in self?.quit() },
            beginDrag: { [weak self] in self?.beginDrag() },
            drag: { [weak self] offset in self?.drag(offset) },
            contentHeightChanged: { [weak self] height in self?.setControlHeight(height) },
            collapse: { [weak self] in self?.collapse() },
            hideButtonFrameChanged: { [weak self] rect in self?.hideButtonRect = rect },
            tooltip: { [weak self] text in self?.showTooltip(text) },
            toggleRecordingPrompt: { [weak self] in self?.toggleRecordingPrompt() },
            recordButtonFrameChanged: { [weak self] rect in self?.recordButtonRect = rect },
            showTranscriptPrompt: { [weak self] in self?.showNamePrompt(.transcript) },
            playButtonFrameChanged: { [weak self] rect in self?.playButtonRect = rect }
        )

        // 空的 sizingOptions：不讓 SwiftUI 內容去驅動視窗大小。
        // 預設會依 intrinsicContentSize 調整視窗，和固定高度的字幕條互相
        // 拉扯，實測會把視窗撐到 2712 點高並讓 origin.y 變負跑出螢幕。
        let captionActions = CaptionPanelActions(
            beginDrag: { [weak self] in self?.beginDrag() },
            drag: { [weak self] offset in self?.drag(offset) },
            beginResize: { [weak self] in self?.beginResize() },
            resize: { [weak self] edges, offset in self?.resize(edges, offset) },
            endResize: { [weak self] in self?.endResize() },
            bubbleLayoutChanged: { [weak self] height, browsing in
                self?.setBubbleLayout(height, browsing: browsing)
            }
        )
        let captionHost = NSHostingView(rootView: RootView(
            controller: controller,
            overlay: overlay,
            actions: captionActions,
            setClickThrough: { [weak self] value in
                self?.panel.ignoresMouseEvents = value
                self?.updateStatusIcon()
                self?.log.info("滑鼠穿透字幕 = \(value)")
            }
        ))
        captionHost.sizingOptions = []
        panel.contentView = captionHost

        let controlHost = NSHostingView(rootView: ControlPanelView(
            controller: controller, overlay: overlay, actions: actions
        ))
        controlHost.sizingOptions = []
        controlPanel.contentView = controlHost

        iconPanel = makeOverlayPanel(height: iconSize)
        iconPanel.setContentSize(NSSize(width: iconSize, height: iconSize))
        let iconHost = NSHostingView(rootView: CollapsedIconView(
            onBegin: { [weak self] in self?.iconDragOrigin = self?.iconPanel.frame.origin },
            onDrag: { [weak self] offset in
                guard let self, let origin = iconDragOrigin else { return }
                iconPanel.setFrameOrigin(NSPoint(x: origin.x + offset.width,
                                                 y: origin.y + offset.height))
            },
            onClick: { [weak self] in self?.expand() }
        ))
        iconHost.sizingOptions = []
        iconPanel.contentView = iconHost

        makeSettingsPanel()

        tooltipPanel = makeOverlayPanel(height: 24, allSpaces: true)
        // 提示框自己不能接滑鼠，否則它蓋到按鈕時會搶走 hover、開始閃爍。
        tooltipPanel.ignoresMouseEvents = true
        tooltipHost = NSHostingView(rootView: TooltipView(text: ""))
        // 提示框要量自己的大小，必須留著 intrinsicContentSize；
        // 設成 [] 的話 fittingSize 永遠是 0x0，提示框就是個看不見的空視窗。
        // 視窗大小仍由 showTooltip 自己設定。
        tooltipHost.sizingOptions = [.intrinsicContentSize]
        tooltipPanel.contentView = tooltipHost
    }

    /// 設定視窗用系統的 HUD 樣式：有標題列可以拖，深色外觀跟字幕搭。
    /// HUD 的關閉鈕太小不好點，拿掉了，改成點設定視窗以外的地方關閉（installSettingsDismiss）。
    /// 仍然是 nonactivatingPanel，調設定不會讓影片失焦；becomesKeyOnlyIfNeeded
    /// 讓它不會把鍵盤搶走（空白鍵還是給影片播放器）。
    private func makeSettingsPanel() {
        settingsPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled, .utilityWindow, .hudWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        settingsPanel.title = "即時字幕設定"
        // 跟字幕面板同一層，打開時排到前面，重疊時才不會被字幕擋住。
        settingsPanel.level = overlay.pinnedOnTop ? .statusBar : .normal
        settingsPanel.collectionBehavior = windowBehavior
        settingsPanel.hidesOnDeactivate = false
        settingsPanel.isReleasedWhenClosed = false
        settingsPanel.becomesKeyOnlyIfNeeded = true
        settingsPanel.delegate = self
        let host = NSHostingView(rootView: SettingsView(
            overlay: overlay,
            setLoginItem: { [weak self] enabled in self?.setLoginItem(enabled) ?? false },
            chooseTranscriptFolder: { [weak self] in self?.chooseTranscriptFolder() },
            contentHeightChanged: { [weak self] height in self?.setSettingsContentHeight(height) }
        ))
        // 內容放在 ScrollView 裡，fittingSize 量不到真正的高度；改由 SettingsView 回報內容高度，
        // 視窗大小由 applySettingsHeight 自己設，不讓 SwiftUI 驅動（見 AGENTS.md「視窗大小」）。
        host.sizingOptions = []
        settingsPanel.contentView = host
    }

    /// 設定裡「逐字稿與錄音」的「選擇…」。
    ///
    /// 選擇視窗是另一個視窗（新版 macOS 甚至是別的行程），點它會被 installSettingsDismiss
    /// 當成「點外面」把設定關掉，所以選的期間用 choosingFolder 暫停。
    /// app 平常不是作用中（nonactivatingPanel），不先 activate 的話選擇視窗會躲在別的 app 後面；
    /// 層級也要比設定視窗高，釘選模式下設定是 .statusBar，否則會被字幕和設定蓋住。
    private func chooseTranscriptFolder() {
        guard !choosingFolder else { return }
        choosingFolder = true
        defer { choosingFolder = false }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = "使用這個資料夾"
        picker.message = "逐字稿、錄音與字幕檔都會存在這個資料夾"
        picker.directoryURL = TranscriptWriter.folder
        picker.level = NSWindow.Level(rawValue: settingsPanel.level.rawValue + 1)
        NSApp.activate()
        guard picker.runModal() == .OK, let url = picker.url else { return }
        UserDefaults.standard.set(url.path, forKey: TranscriptWriter.customFolderKey)
        log.info("逐字稿資料夾改為 \(url.path)")
    }

    // MARK: - 命名泡泡（錄音、逐字稿）

    /// 控制列按鈕在螢幕上的位置（AppKit 座標）。控制面板無邊框，內容高度就是視窗高度。
    private func screenRect(ofControlButton rect: CGRect?) -> CGRect? {
        guard let rect else { return nil }
        let frame = controlPanel.frame
        return CGRect(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY,
                      width: rect.width, height: rect.height)
    }

    /// 泡泡的箭頭指著哪顆按鈕：錄音命名指錄音鈕，逐字稿命名指播放鈕。
    private func anchorRect(for kind: NamePromptView.Kind) -> CGRect? {
        screenRect(ofControlButton: kind == .recording ? recordButtonRect : playButtonRect)
    }

    private func toggleRecordingPrompt() {
        if namePrompt != nil && namePromptKind == .recording {
            cancelNamePrompt()
        } else if !controller.isRecording {
            showNamePrompt(.recording)
        }
    }

    /// 從按鈕上方冒出命名泡泡，預填預設名稱並全選，直接按 Enter 就用預設名稱。
    ///
    /// 不用 NSAlert（見 NamePromptView）。泡泡是 nonactivatingPanel＋可成為 key：
    /// 打字不用讓 app 變成作用中，影片播放器留在前面；關掉時 surrenderKeyboard 把鍵盤還給它，
    /// 回到影片按空白鍵就有反應。掛成字幕的子視窗，層級跟字幕一樣，釘選時才不會被字幕蓋住。
    /// 每次都建新的視窗與內容，輸入框才會重新取得焦點、倒數也從頭算。
    private func showNamePrompt(_ kind: NamePromptView.Kind) {
        // 同時只開一個：開逐字稿命名時錄音命名還開著的話，先收掉。
        closeNamePrompt()
        guard let button = anchorRect(for: kind) else { return }
        showTooltip(nil)
        let width = NamePromptView.width
        let visible = (controlPanel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 4000, height: 4000)
        // 泡泡盡量以按鈕為中心，超出螢幕就往內推，箭頭照樣對準按鈕。
        let x = min(max(button.midX - width / 2, visible.minX + 4), visible.maxX - width - 4)
        let defaultName = kind == .recording
            ? CaptionController.defaultRecordingName()
            : CaptionController.defaultTranscriptName()

        let prompt = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 100),
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        prompt.isReleasedWhenClosed = false
        prompt.isOpaque = false
        prompt.backgroundColor = .clear
        prompt.hasShadow = true
        prompt.hidesOnDeactivate = false
        prompt.level = panel.level
        prompt.collectionBehavior = windowBehavior
        let host = NSHostingView(rootView: NamePromptView(
            kind: kind,
            defaultName: defaultName,
            arrowX: button.midX - x,
            onConfirm: { [weak self, weak prompt] name in
                guard let self, prompt === self.namePrompt else { return }
                self.confirmNamePrompt(kind, name: name, defaultName: defaultName)
            },
            // 自動取消的計時器可能在泡泡已被別的方式關掉後才到，只認自己這個視窗。
            onCancel: { [weak self, weak prompt] in
                guard let self, prompt === self.namePrompt else { return }
                self.cancelNamePrompt()
            }
        ))
        // 跟提示浮窗一樣要量自己的高度，留著 intrinsicContentSize；位置仍由這裡設定。
        host.sizingOptions = [.intrinsicContentSize]
        prompt.contentView = host
        host.layoutSubtreeIfNeeded()
        let height = host.fittingSize.height
        // 箭頭尖端貼在按鈕上緣上方一點點。
        prompt.setFrame(NSRect(x: x, y: button.maxY + 2, width: width, height: height), display: true)
        panel.addChildWindow(prompt, ordered: .above)
        prompt.makeKeyAndOrderFront(nil)
        namePrompt = prompt
        namePromptKind = kind
        log.info("顯示命名泡泡（\(kind == .recording ? "錄音" : "逐字稿")）")
    }

    private func confirmNamePrompt(_ kind: NamePromptView.Kind, name: String, defaultName: String) {
        closeNamePrompt()
        switch kind {
        case .recording:
            Task { await controller.startRecording(named: name) }
        case .transcript:
            // 沒改預填的名字就是不命名：預填的時間跟實際建檔的時間可能差幾秒，改了反而對不上。
            guard name != defaultName else { return }
            controller.nameTranscript(name)
        }
    }

    private func cancelNamePrompt() {
        guard namePrompt != nil else { return }
        closeNamePrompt()
        log.info("取消命名泡泡")
    }

    private func closeNamePrompt() {
        guard let prompt = namePrompt else { return }
        namePrompt = nil
        let hadKeyboard = prompt.isKeyWindow
        prompt.parent?.removeChildWindow(prompt)
        prompt.orderOut(nil)
        // 懸浮模式下 app 不是作用中，鍵盤要還給影片播放器，否則空白鍵會送到這裡。
        if overlay.pinnedOnTop, hadKeyboard { surrenderKeyboard() }
    }

    /// 點命名泡泡以外的地方就取消，跟設定視窗一樣用 local＋global 兩種監聽。
    /// 錄音命名時錄音鈕本身不算：按鈕自己會切換開關，這裡先關掉的話按鈕又會把它打開。
    /// 逐字稿命名時點播放鈕是停止字幕，泡泡照樣收掉。
    private func installNamePromptDismiss() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let window = event.window
            MainActor.assumeIsolated {
                guard let self, let prompt = self.namePrompt, window !== prompt else { return }
                if self.namePromptKind == .recording,
                   let button = self.anchorRect(for: .recording),
                   button.contains(NSEvent.mouseLocation) { return }
                self.cancelNamePrompt()
            }
            return event
        }
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let prompt = self.namePrompt,
                      !prompt.frame.contains(NSEvent.mouseLocation) else { return }
                self.cancelNamePrompt()
            }
        }
    }

    private func toggleSettings() {
        settingsPanel.isVisible ? settingsPanel.close() : showSettings()
    }

    private func showSettings() {
        // 可能在系統設定裡被改掉，每次打開都重讀。
        overlay.loginItemEnabled = SMAppService.mainApp.status == .enabled
        settingsPanel.contentView?.layoutSubtreeIfNeeded()
        applySettingsHeight(keepTop: settingsPositioned)
        if !settingsPositioned {
            // 第一次：右下角對齊字幕面板右上角，放不下就夾回螢幕裡。
            let size = settingsPanel.frame.size
            var origin = NSPoint(x: panel.frame.maxX - size.width, y: panel.frame.maxY + 8)
            if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
                origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
                origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
            }
            settingsPanel.setFrameOrigin(origin)
            settingsPositioned = true
        }
        settingsPanel.orderFrontRegardless()
        attachSettingsPanel()
        overlay.settingsVisible = true
    }

    /// SettingsView 回報的內容高度（固定頂列＋捲動內容）。
    private var settingsContentHeight: CGFloat = 400

    /// 分類展開／收合、說明打開都會改內容高度，視窗跟著長縮。
    /// 延到下一輪主執行緒：在 SwiftUI 排版途中改視窗大小會再觸發排版，泡泡曾因此卡死（v0.1.78）。
    private func setSettingsContentHeight(_ height: CGFloat) {
        guard height > 0, abs(height - settingsContentHeight) > 0.5 else { return }
        settingsContentHeight = height
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settingsPanel.isVisible else { return }
            self.applySettingsHeight(keepTop: true)
        }
    }

    /// 視窗高度＝內容高度，但不超過 560 點或螢幕可用高度，超過的部分在視窗裡捲。
    /// keepTop：標題列不動、往下長縮，使用者點的分類標題才不會跑掉。
    private func applySettingsHeight(keepTop: Bool) {
        let screen = (settingsPanel.screen ?? panel.screen ?? NSScreen.main)?.visibleFrame
        let maxHeight = min(560, (screen?.height ?? 800) - 60)
        let contentHeight = min(max(settingsContentHeight.rounded(.up), 120), maxHeight)
        let old = settingsPanel.frame
        var frame = settingsPanel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 360, height: contentHeight))
        frame.origin.x = old.minX
        frame.origin.y = keepTop ? old.maxY - frame.height : old.minY
        if let screen, frame.minY < screen.minY {
            // 往下長超出螢幕就整個往上推，標題列仍留在螢幕裡。
            frame.origin.y = min(screen.minY, screen.maxY - frame.height)
        }
        guard frame != old else { return }
        settingsPanel.setFrame(frame, display: true)
    }

    /// 設定視窗掛成字幕的子視窗：字幕被拖到別的桌面（指揮中心或拖到畫面邊緣）時一起走，
    /// 不會留在原本的桌面。設定視窗自己仍可拖動，關閉時在 windowWillClose 拆掉。
    private func attachSettingsPanel() {
        if settingsPanel.parent !== panel { panel.addChildWindow(settingsPanel, ordered: .above) }
    }

    private func detachSettingsPanel() {
        settingsPanel.parent?.removeChildWindow(settingsPanel)
    }

    // MARK: - 拖曳與調整大小

    private func beginDrag() { dragOrigin = controlPanel.frame.origin }

    private func drag(_ offset: CGSize) {
        guard let origin = dragOrigin else { return }
        layout(at: NSPoint(x: origin.x + offset.width, y: origin.y + offset.height))
    }

    /// 從畫面上實際的高度開始拉：泡泡把面板撐高時，從 captionHeight 起算的話，
    /// 往上拉的前一段會沒有反應。
    /// 跟隨最新時視窗高度由泡泡決定，拉邊框改的是「看歷史時」的高度，從 captionHeight 起算。
    private func beginResize() {
        let start = !bubbleBrowsing ? captionHeight : panel.frame.height
        resizeStart = (controlPanel.frame, start)
    }

    /// 底邊貼著控制面板不動；拉左邊時右邊不動，所以 x 要跟著寬度回推。
    private func resize(_ edges: ResizeEdges, _ offset: CGSize) {
        guard let start = resizeStart else { return }
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 4000, height: 4000)
        var width = start.control.width
        if edges.contains(.right) { width += offset.width }
        if edges.contains(.left) { width -= offset.width }
        width = min(max(width, minCaptionWidth), visible.width)
        var height = start.height
        if edges.contains(.top) { height += offset.height }
        height = min(max(height, minCaptionHeight),
                     max(minCaptionHeight, visible.maxY - start.control.maxY))
        captionWidth = width
        captionHeight = height
        let x = edges.contains(.left) ? start.control.maxX - width : start.control.minX
        layout(at: NSPoint(x: x, y: start.control.minY))
    }

    private func endResize() {
        resizeStart = nil
        UserDefaults.standard.set(Double(captionWidth), forKey: SizeKeys.width)
        UserDefaults.standard.set(Double(captionHeight), forKey: SizeKeys.height)
        log.info("字幕面板大小 = \(Int(captionWidth))x\(Int(captionHeight))")
    }

    /// 按鈕中心點相對於控制面板左下角的位移（AppKit 座標，y 往上）。
    /// 控制面板高度會變（設定列），但按鈕在最底下那一列，離底邊的距離不變。
    private var hideButtonOffset: CGVector {
        guard let rect = hideButtonRect,
              let height = controlPanel.contentView?.bounds.height else {
            return CGVector(dx: 12 + iconSize / 2, dy: 18)
        }
        return CGVector(dx: rect.midX, dy: height - rect.midY)
    }

    /// 字幕和控制面板都收起來，只留一個小圖標，圖標就在隱藏按鈕原本的位置，
    /// 滑鼠不用移動就能再點一下恢復。
    private func collapse() {
        guard !isCollapsed else { return }
        let control = controlPanel.frame.origin
        let offset = hideButtonOffset
        iconPanel.setFrameOrigin(NSPoint(x: control.x + offset.dx - iconSize / 2,
                                         y: control.y + offset.dy - iconSize / 2))
        isCollapsed = true
        settingsPanel.close()
        hidePanels()
        // 圖標會記得上次所在的桌面；字幕被搬過桌面後，不處理的話圖標會出現在舊桌面。
        bringToActiveSpace([iconPanel]) { self.iconPanel.orderFrontRegardless() }
        log.info("縮成小圖標")
    }

    /// 反過來：圖標若被拖走，恢復時讓隱藏按鈕對準圖標現在的位置，
    /// 字幕和控制列跟著搬過去。
    private func expand() {
        isCollapsed = false
        let icon = iconPanel.frame
        let offset = hideButtonOffset
        layout(at: NSPoint(x: icon.midX - offset.dx, y: icon.midY - offset.dy))
        iconPanel.orderOut(nil)
        // 同理：圖標可能被拖到別的桌面，字幕要在點圖標的這個桌面出現。
        bringToActiveSpace([panel, controlPanel]) { self.showPanels() }
        log.info("從小圖標恢復")
    }

    /// 擺在主畫面底部置中，距離底部留一點空間避開 Dock。
    private func positionPanel() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        captionWidth = min(max(captionWidth, minCaptionWidth), visible.width)
        captionHeight = min(captionHeight, visible.height - controlHeight - 24)
        layout(at: NSPoint(x: visible.midX - captionWidth / 2, y: visible.minY + 24))
    }

    /// 以控制面板左下角為基準，控制面板在下、字幕緊貼在它上面。
    /// 兩個視窗的位置都只從這裡算，拖曳時才會一起移動、不會錯開。
    private func layout(at origin: NSPoint) {
        // 搬字幕時會同步觸發 didMove／didResize → realignControlPanel；這裡馬上就會擺好控制列，
        // 不用它插手（否則縮放的每一步都多排一次視窗、多寫一行記錄）。
        isLayingOut = true
        defer { isLayingOut = false }
        // 先搬字幕再搬控制面板：控制面板是字幕的子視窗，搬字幕時它會被一起平移，
        // 順序反過來的話控制面板會被多移一次。
        // 泡泡撐高時以不超出畫面頂端為限。
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
        let room = (visible?.maxY ?? .greatestFiniteMagnitude) - (origin.y + controlHeight)
        let height = max(30, min(displayedCaptionHeight, room))
        panel.setFrame(
            NSRect(x: origin.x, y: origin.y + controlHeight,
                   width: captionWidth, height: height),
            display: true
        )
        controlPanel.setFrame(
            NSRect(x: origin.x, y: origin.y, width: captionWidth, height: controlHeight),
            display: true
        )
    }

    /// 字幕視窗實際的高度：跟隨最新＝剛好包住泡泡；
    /// 看歷史＝使用者拉的（比泡泡矮的話以泡泡為準，免得一捲反而變小）。
    private var displayedCaptionHeight: CGFloat {
        guard bubbleHeight > 0 else { return captionHeight }
        return bubbleBrowsing ? max(captionHeight, bubbleHeight) : bubbleHeight
    }

    /// 泡泡的高度或看歷史狀態變了：底邊（控制面板）不動，字幕面板往上長或縮回。
    private func setBubbleLayout(_ height: CGFloat, browsing: Bool) {
        let rounded = ceil(height)
        guard abs(rounded - bubbleHeight) > 1 || browsing != bubbleBrowsing else { return }
        bubbleHeight = rounded
        bubbleBrowsing = browsing
        // 一律延到下一輪主執行緒再排：回報常在 SwiftUI 排版途中送來（例如 layout(at:) 搬字幕時），
        // 當場重排會巢狀呼叫 layout(at:)。v0.1.78 就這樣在啟動擺位時讀到還在 (0,0) 的控制列，
        // 字幕被搬到螢幕左下角；也會讓「改視窗→重新量→改視窗」在同一個呼叫堆疊裡打轉。
        guard !bubbleRelayoutPending else { return }
        bubbleRelayoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bubbleRelayoutPending = false
            // 正在拉邊框時不插手，放開後下一次回報再套用。
            guard self.resizeStart == nil else { return }
            self.layout(at: self.controlPanel.frame.origin)
        }
    }

    /// 控制面板內容變高時，底邊不動、往上長，字幕跟著往上推。
    private func setControlHeight(_ height: CGFloat) {
        let rounded = ceil(height) + 4
        guard abs(rounded - controlHeight) > 0.5 else { return }
        controlHeight = rounded
        layout(at: controlPanel.frame.origin)
    }

    private func showPanels() {
        panel.orderFrontRegardless()
        // 控制面板後排到前面，重疊時才會蓋在字幕上而不是被蓋住。
        controlPanel.orderFrontRegardless()
        // 控制面板掛成字幕的子視窗：指揮中心才會把兩者當成同一個視窗，
        // 拖到別的桌面時一起走，而不是拆成兩塊。滑鼠穿透仍是各視窗自己的設定，不受影響。
        if controlPanel.parent !== panel {
            panel.addChildWindow(controlPanel, ordered: .above)
        }
        if settingsPanel.isVisible { attachSettingsPanel() }
    }

    private func hidePanels() {
        showTooltip(nil)
        detachControlPanel()
        panel.orderOut(nil)
        controlPanel.orderOut(nil)
    }

    /// 收起字幕前先拆掉子視窗關係，由 showPanels 重新掛上。
    /// 不拆的話，父視窗 orderOut 時子視窗的去留由 AppKit 決定，不好掌握。
    private func detachControlPanel() {
        if controlPanel.parent === panel { panel.removeChildWindow(controlPanel) }
        // 設定視窗也是子視窗，一起拆，免得跟著字幕被收起來。showPanels 會掛回去。
        detachSettingsPanel()
        // 字幕要收起或換視窗了，命名泡泡直接取消，不留一個對不到錄音鈕的泡泡。
        cancelNamePrompt()
    }

    /// 在滑鼠游標上方顯示提示；nil 收起。
    /// 顯示期間用計時器追游標位置：App 不是作用中的，收不到 mouseMoved。
    private func showTooltip(_ text: String?) {
        guard let text else {
            tooltipTimer?.invalidate()
            tooltipTimer = nil
            tooltipPanel.orderOut(nil)
            return
        }
        if tooltipHost.rootView.text != text {
            tooltipHost.rootView = TooltipView(text: text)
        }
        tooltipHost.layoutSubtreeIfNeeded()
        let size = tooltipHost.fittingSize
        tooltipPanel.setContentSize(size)
        moveTooltipToMouse()
        tooltipPanel.orderFrontRegardless()

        if tooltipTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.moveTooltipToMouse() }
            }
            RunLoop.main.add(timer, forMode: .common)
            tooltipTimer = timer
        }
    }

    private func moveTooltipToMouse() {
        let size = tooltipPanel.frame.size
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y + 16)
        // 別讓提示跑出螢幕：左右夾住，上面放不下就改放游標下方。
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            if origin.y + size.height > visible.maxY {
                origin.y = mouse.y - 24 - size.height
            }
        }
        if origin != tooltipPanel.frame.origin {
            tooltipPanel.setFrameOrigin(origin)
        }
    }

    /// 游標碰到字幕或控制面板時顯示正常明暗度，離開就退淡。
    /// 用輪詢而不是 onHover / tracking area：字幕開了滑鼠穿透後收不到任何滑鼠事件，
    /// 而且非作用中 App 也收不到 mouseMoved。每秒 10 次只是比對幾個矩形，成本可忽略。
    private func startPointerTracking() {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePointerInside()
                self?.guardControlAlignment()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    /// 保險：控制列偶爾會跟字幕分家（使用者截圖：只改大小不會發 didMove、跨桌面拖曳後子視窗沒跟準），
    /// 通知漏掉的情況靠這裡每 0.1 秒補一次。按著滑鼠時不動手，免得跟系統拖曳或自己的縮放搶位置；
    /// 字幕在別的桌面時也不動，realign 會把視窗排到前面。
    private func guardControlAlignment() {
        guard NSEvent.pressedMouseButtons == 0, panel.isVisible, panel.isOnActiveSpace else { return }
        realignControlPanel()
    }

    private func updatePointerInside() {
        let mouse = NSEvent.mouseLocation
        var inside = false
        // 字幕在別的桌面時，游標經過同一塊位置不算在 app 上；否則離開時會觸發 releaseKeyboard，
        // 把另一個桌面上的字幕排到最上層，切回去時看起來像自己跳上來。
        if !isCollapsed && controlPanel.isVisible && panel.isOnActiveSpace {
            // 調設定時游標在設定視窗上，也要算「在 app 上」，否則一邊拉滑桿一邊在退淡、看不出效果。
            let overControls = controlPanel.frame.contains(mouse)
                || (settingsPanel.isVisible && settingsPanel.frame.contains(mouse))
            let overCaption = panel.frame.contains(mouse)
            if overlay.fadeWhenPointerAway && !overlay.pointerInside {
                // 已經退淡時，游標掃過字幕不恢復，要碰到控制列才恢復：字幕面板通常很大、蓋在影片上，
                // 看影片時游標經過一下就整塊亮起來很干擾（使用者要求）。
                // 例外是在字幕上按下滑鼠（要反白、拖曳或拉邊框），這時看不清楚字反而礙事；
                // 開了穿透時那一下是點到底下的影片，不算。
                let clickedCaption = overCaption && !panel.ignoresMouseEvents
                    && NSEvent.pressedMouseButtons != 0
                inside = overControls || clickedCaption
            } else {
                // 已經亮著時仍以字幕＋控制列整塊範圍判斷，從控制列移到字幕上讀字、反白不會又退淡。
                inside = overCaption || overControls
            }
        }
        if inside != overlay.pointerInside {
            overlay.pointerInside = inside
            if !inside { releaseKeyboard() }
        }
    }

    /// App 選單裡沒有「編輯」選單，⌘C 不會自動對應到 copy:。
    /// 原本覆寫 CaptionPanel.performKeyEquivalent，實測收不到（記錄顯示面板確實成了 key，
    /// 但 ⌘C 沒走到那裡）。改用 local monitor：App 收到的每個鍵盤事件派送前都會先經過這裡。
    /// copy: 送到第一回應者，也就是 SwiftUI 反白中的那段文字——右鍵「拷貝」用的是同一招，已確認有效。
    private func installCopyShortcut() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // 先取出單純的值，NSEvent 本身不能跨進 MainActor.assumeIsolated。
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let command = flags.contains(.command)
            // 不能只看 charactersIgnoringModifiers：注音輸入法下 ⌘C 會變成「⌘ㄏ」（實測記錄），
            // 所以也比對實體按鍵位置（kVK_ANSI_C = 8、kVK_ANSI_A = 0）。
            // 字元比對留著，給 Dvorak 這類 C 不在 QWERTY 位置的鍵盤配置。
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            let key: String = !command ? ""
                : (chars == "c" || event.keyCode == 8) ? "c"
                : (chars == "a" || event.keyCode == 0) ? "a"
                : chars
            let keyCode = event.keyCode
            let rawChars = event.charactersIgnoringModifiers
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                // 錄製快捷鍵時，按鍵全部交給錄製，⌘C 也是可以錄的組合。
                if self.handleRecordingKey(keyCode: keyCode, flags: flags, characters: rawChars) {
                    return true
                }
                // 命名泡泡在打字：沒有編輯選單，⌘C／⌘V／⌘X／⌘A／⌘Z 不會自動送到輸入框，這裡轉過去。
                // 不能落到下面字幕面板的 ⌘C 處理，否則複製的是字幕。
                if let prompt = self.namePrompt, NSApp.keyWindow === prompt {
                    guard flags == .command else { return false }
                    let edit: Selector? = switch (key, keyCode) {
                    case ("c", _): #selector(NSText.copy(_:))
                    case ("a", _): #selector(NSText.selectAll(_:))
                    case ("v", _), (_, 9): #selector(NSText.paste(_:))
                    case ("x", _), (_, 7): #selector(NSText.cut(_:))
                    case ("z", _), (_, 6): Selector(("undo:"))
                    default: nil
                    }
                    guard let edit else { return false }
                    return prompt.firstResponder?.tryToPerform(edit, with: nil) ?? false
                }
                guard flags == .command, key == "c" || key == "a" else { return false }
                // 直接送給字幕面板的第一回應者，沿著 responder chain 找得到 copy: 的人。
                // 不用 sendAction(to: nil)：那要求字幕面板此刻正是 key window，記錄顯示不一定成立。
                let action = key == "c" ? #selector(NSText.copy(_:)) : #selector(NSText.selectAll(_:))
                let responder = self.panel.firstResponder
                let handled = responder?.tryToPerform(action, with: self.panel) ?? false
                self.log.info("⌘\(key)（key window = \(self.describe(NSApp.keyWindow))）：第一回應者 = \(responder.map { String(describing: type(of: $0)) } ?? "nil")，\(handled ? "已處理" : "沒有對象")")
                return handled
            }
            return handled ? nil : event
        }

        // 診斷：字幕面板什麼時候拿到、失去鍵盤。
        let center = NotificationCenter.default
        for (name, label) in [(NSWindow.didBecomeKeyNotification, "取得"),
                              (NSWindow.didResignKeyNotification, "失去")] {
            // object 不綁 panel：切換釘選模式時字幕面板會換成新視窗。
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, window === self.panel else { return }
                    self.log.info("字幕面板\(label)鍵盤")
                }
            }
        }
    }

    private func describe(_ window: NSWindow?) -> String {
        guard let window else { return "nil" }
        if window === panel { return "字幕面板" }
        if window === controlPanel { return "控制面板" }
        if window === settingsPanel { return "設定" }
        return String(describing: type(of: window))
    }

    // MARK: - 快捷鍵隱藏／顯示

    private func installToggleShortcut() {
        shortcuts = ShortcutManager { [weak self] action in
            switch action {
            case .toggleOverlay: self?.toggleByShortcut()
            case .toggleSettings: self?.toggleSettingsByShortcut()
            }
        }
        for action in ShortcutAction.allCases { applyShortcut(overlay.shortcut(for: action), for: action) }
        overlay.onShortcutChange = { [weak self] action, shortcut in
            self?.applyShortcut(shortcut, for: action)
        }
        overlay.onRecordingChange = { [weak self] action in
            self?.setRecordingShortcut(action)
        }
        // 錄到修飾鍵手勢（⌃⌥ 一起按、⌘ 連按兩下）。修飾鍵＋一般鍵由 handleRecordingKey 收。
        shortcuts.onRecorded = { [weak self] shortcut in self?.finishRecording(shortcut) }
    }

    private func applyShortcut(_ shortcut: ToggleShortcut, for action: ShortcutAction) {
        shortcuts.set(shortcut, for: action)
        overlay.failedShortcuts = shortcuts.failed
        let failed = shortcuts.failed.contains(action) ? "（註冊失敗，已被佔用）" : ""
        log.info("\(action.title)快捷鍵 = \(shortcut.label)\(failed)")
    }

    /// 錄到一組快捷鍵：跟另一個動作重複就嗶一聲、繼續錄，否則存起來結束錄製。
    private func finishRecording(_ shortcut: ToggleShortcut) {
        guard let action = overlay.recordingShortcut else { return }
        let others = ShortcutAction.allCases.filter { $0 != action }
        if others.contains(where: { overlay.shortcut(for: $0).sameKeys(as: shortcut) }) {
            NSSound.beep()
            return
        }
        overlay.setShortcut(shortcut, for: action)
        overlay.recordingShortcut = nil
    }

    /// 開始／結束錄製。錄「修飾鍵＋一般鍵」要收得到按鍵，設定視窗得暫時成為 key window；
    /// 它是 nonactivatingPanel，成為 key 也不會讓 app 變成作用中、影片不會失焦（字幕面板的 ⌘C 同一招）。
    private func setRecordingShortcut(_ action: ShortcutAction?) {
        shortcuts.isRecording = action != nil
        overlay.failedShortcuts = shortcuts.failed
        if let action {
            settingsPanel.makeKey()
            log.info("開始錄製「\(action.title)」快捷鍵")
        } else {
            releaseSettingsKeyboard()
        }
    }

    /// 錄完把鍵盤還給影片播放器，不然空白鍵會一直送到設定視窗。
    /// 跟 releaseKeyboard 一樣交給 surrenderKeyboard。一般視窗模式下 app 本來就是作用中的，不用還。
    private func releaseSettingsKeyboard() {
        guard overlay.pinnedOnTop, settingsPanel.isKeyWindow else { return }
        surrenderKeyboard()
    }

    /// 錄製中按下的鍵。回傳 true 表示吃掉這個事件。
    /// esc 單按是取消；一般鍵至少要配 ⌘⌥⌃ 其中一個，只配 ⇧ 或不配的話打字時會一直誤觸。
    private func handleRecordingKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Bool {
        guard overlay.recordingShortcut != nil else { return false }
        let mods = flags.intersection([.command, .option, .control, .shift])
        if keyCode == UInt16(kVK_Escape) && mods.isEmpty {
            overlay.recordingShortcut = nil
            return true
        }
        guard !mods.intersection([.command, .option, .control]).isEmpty else {
            NSSound.beep()
            return true
        }
        var cg: CGEventFlags = []
        if mods.contains(.command) { cg.insert(.maskCommand) }
        if mods.contains(.option) { cg.insert(.maskAlternate) }
        if mods.contains(.control) { cg.insert(.maskControl) }
        if mods.contains(.shift) { cg.insert(.maskShift) }
        finishRecording(ToggleShortcut(
            kind: .key, modifiers: cg.rawValue, keyCode: keyCode,
            keyName: ToggleShortcut.keyName(keyCode: keyCode, characters: characters)
        ))
        return true
    }

    /// 開關設定的快捷鍵。設定視窗掛在字幕底下，字幕看不到（藏起來、縮成小圖標、在別的桌面）時
    /// 先把字幕叫到目前的桌面，再開設定，不然設定會開在看不到的地方。
    private func toggleSettingsByShortcut() {
        if settingsPanel.isVisible && settingsPanel.isOnActiveSpace {
            settingsPanel.close()
            log.info("快捷鍵：關閉設定")
            return
        }
        if isCollapsed {
            hiddenByShortcut = false
            expand()
        } else if hiddenByShortcut || !panel.isVisible || !panel.isOnActiveSpace {
            moveToCurrentSpace()
        }
        bringToActiveSpace([settingsPanel]) { self.showSettings() }
        log.info("快捷鍵：開啟設定")
    }

    /// 快捷鍵：眼前看得到字幕（或小圖標）就整個藏起來，看不到就叫到目前的桌面。
    /// 「看不到」包括字幕在別的桌面、釘選時在別的全螢幕被收起來——使用者按快捷鍵就是想看到字幕，
    /// 所以顯示一律走「搬到目前的桌面」：在全螢幕影片上按，字幕就跟進這個全螢幕。
    private func toggleByShortcut() {
        let shown = isCollapsed ? iconPanel! : panel!
        if !hiddenByShortcut && shown.isVisible && shown.isOnActiveSpace {
            hiddenByShortcut = true
            showTooltip(nil)
            settingsPanel.close()
            detachControlPanel()
            for window in [panel, controlPanel, iconPanel] as [NSWindow] {
                window.orderOut(nil)
            }
            log.info("快捷鍵：隱藏字幕")
        } else {
            moveToCurrentSpace()
            log.info("快捷鍵：顯示字幕")
        }
    }

    // MARK: - 釘選與桌面

    /// 「釘選在最上層」：開著時是不搶焦點、浮在所有 app 之上的懸浮字幕；
    /// 關掉就是一般 app 視窗。nonactivatingPanel 建立後再改 styleMask 不可靠，
    /// 所以換成新視窗，把原本的內容（SwiftUI host）搬過去。提示浮窗不換。
    private func applyPinned(_ pinned: Bool) {
        // 切換模式時就在目前的桌面上，以它為主桌面。
        hiddenOffHome = false
        joinedAllSpaces = false
        setHomeToActiveSpace(userInitiated: false)
        detachControlPanel()
        detachSettingsPanel()
        panel = replace(panel, keyable: true)
        controlPanel = replace(controlPanel)
        iconPanel = replace(iconPanel)
        settingsPanel.level = pinned ? .statusBar : .normal
        settingsPanel.collectionBehavior = windowBehavior
        if hiddenByShortcut {
            // 快捷鍵藏起來的狀態下切換模式（例如從選單）：新視窗也維持藏著。
        } else if isCollapsed {
            iconPanel.orderFrontRegardless()
        } else {
            showPanels()
        }
        if settingsPanel.isVisible {
            settingsPanel.orderFrontRegardless()
            attachSettingsPanel()
        }
        log.info("釘選在最上層 = \(pinned)")
    }

    /// 用目前的模式建一個新視窗取代舊的：內容、位置、穿透設定都搬過去。
    private func replace(_ old: NSPanel, keyable: Bool = false) -> NSPanel {
        let new = makeOverlayPanel(height: old.frame.height, keyable: keyable)
        let content = old.contentView
        old.contentView = NSView()
        new.contentView = content
        new.setFrame(old.frame, display: false)
        new.ignoresMouseEvents = old.ignoresMouseEvents
        old.orderOut(nil)
        return new
    }

    /// 一般視窗模式下，點字幕或控制列時確保 app 變成作用中。
    /// 可以成為 key 的字幕面板系統會自己處理；控制列不能成為 key，保險起見自己叫一次。
    private func installActivateOnClick() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let window = event.window
            MainActor.assumeIsolated {
                guard let self, !self.overlay.pinnedOnTop, !NSApp.isActive,
                      window === self.panel || window === self.controlPanel
                        || window === self.iconPanel else { return }
                NSApp.activate()
            }
            return event
        }
    }

    /// 點設定視窗以外的地方就關掉設定視窗。
    /// 要兩種監聽：local 收自己 app 視窗上的點擊（例如字幕面板），global 收別的 app 上的點擊
    /// （字幕開穿透時點字幕其實是點到底下的 app，也走這條）。global 監聽滑鼠不需要輔助使用權限。
    /// 控制列上的點擊不算：齒輪按鈕自己會切換開關，這裡先關掉的話齒輪又會把它打開；
    /// 其他按鈕（透明度等）按了順便看設定效果，也不該把設定關掉。
    private func installSettingsDismiss() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let window = event.window
            MainActor.assumeIsolated {
                guard let self, self.settingsPanel.isVisible, !self.choosingFolder,
                      window !== self.settingsPanel, window !== self.controlPanel,
                      window == nil || window !== self.namePrompt else { return }
                self.settingsPanel.close()
            }
            return event
        }
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settingsPanel.isVisible, !self.choosingFolder else { return }
                // 全域事件的位置可能落在自己的視窗範圍裡（例如穿透中的字幕），一律用游標位置判斷。
                let mouse = NSEvent.mouseLocation
                guard !self.settingsPanel.frame.contains(mouse),
                      !self.controlPanel.frame.contains(mouse) else { return }
                self.settingsPanel.close()
            }
        }
    }

    /// 字幕和控制面板是兩個視窗，在指揮中心只能一次拖一個到別的桌面。
    /// 切換桌面時，若其中一個在目前桌面、另一個不在，就把另一個叫過來，兩者才不會分家。
    /// 收起再排回前面（orderOut ＋ orderFront）會讓視窗落在目前的桌面。
    private func installSpaceSync() {
        // 系統拖曳（performDrag）是非同步的，拖完沒有回呼；改看字幕視窗移動的通知，每次移動後對齊控制列。
        // 只改大小（例如拉右邊）不會發 didMove，所以 didResize 也要看，否則控制列寬度會跟不上。
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, window === self.panel else { return }
                    self.realignControlPanel()
                }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spaceDidChange()
                // 跨桌面拖曳時，子視窗（控制列）可能沒跟準，換完桌面重新對齊。
                self.realignControlPanel()
            }
        }
    }

    // MARK: - 釘選模式：主桌面＋全螢幕

    /// 釘選時的規則：字幕待在主桌面，另外跟進「從主桌面直接進入的全螢幕」（例如影片切全螢幕），
    /// 但不出現在其他一般桌面、也不出現在原本就開著的全螢幕 app（例如全螢幕的 Claude）上。
    /// 系統沒有這種設定。做法：平常是只待一個桌面的一般行為（.managed），切到別的桌面時
    /// 系統自然不帶著它、不會閃；只有在跟隨的全螢幕裡，才暫時改成跨所有桌面讓它出現。
    /// （曾經一直設成跨所有桌面、到別的桌面再收起來：切換動畫中字幕會跟著滑過去，閃一下才消失。）
    private func spaceDidChange() {
        let active = Spaces.active
        if let active, let all = Spaces.all() {
            let ids = Set(all.map(\.id))
            let isFullScreen = all.first { $0.id == active }?.isFullScreen ?? false
            // 從主桌面切過來、而且是剛出現的全螢幕桌面：就是在主桌面上把影片切成全螢幕。
            if isFullScreen, lastActiveSpace == homeSpace, !knownSpaces.contains(active) {
                companionSpaces.insert(active)
                log.info("釘選：從主桌面進入全螢幕（桌面 \(active)），字幕跟過去")
            }
            companionSpaces.formIntersection(ids)
            knownSpaces = ids
            if overlay.pinnedOnTop && !isFullScreen && active != homeSpace {
                let shown = isCollapsed ? iconPanel! : panel!
                if homeSpace == nil && !hiddenByShortcut {
                    // 啟動時在全螢幕桌面上、還沒有主桌面：第一個到達的一般桌面就是主桌面。
                    // 視窗是在那個全螢幕上建立的，要搬過來。
                    lastActiveSpace = active
                    moveToCurrentSpace()
                    return
                } else if !joinedAllSpaces && !hiddenOffHome && shown.isVisible && shown.isOnActiveSpace {
                    // 字幕被拖到這個桌面（指揮中心或拖到畫面邊緣）：這裡就是新的主桌面。
                    homeSpace = active
                    log.info("釘選：字幕被搬到桌面 \(active)，改為主桌面")
                }
            }
        }
        lastActiveSpace = active
        updatePinnedVisibility()
    }

    private func updatePinnedVisibility() {
        // 拿不到桌面資訊（私有 API 失效）時什麼都不做：維持只待一個桌面的一般行為。
        guard overlay.pinnedOnTop, let active = Spaces.active else { return }
        if homeSpace == nil || active == homeSpace {
            // 回到主桌面：改回只待一個桌面，視窗就留在這裡。
            setJoinAllSpaces(false)
            if hiddenOffHome { revealOverlay() }
        } else if companionSpaces.contains(active) {
            setJoinAllSpaces(true)
            revealOverlay()
            log.info("釘選：在跟隨的全螢幕顯示字幕（桌面 \(active)）")
        } else if joinedAllSpaces && !hiddenOffHome {
            // 從跟隨的全螢幕直接切到其他桌面：跨桌面的視窗會跟過來，只好收起來（這個情況仍會閃一下）。
            concealOverlay()
            log.info("釘選：收起字幕（桌面 \(active)）")
        }
    }

    private func setJoinAllSpaces(_ join: Bool) {
        guard join != joinedAllSpaces else { return }
        joinedAllSpaces = join
        for window in [panel, controlPanel, iconPanel, settingsPanel] as [NSWindow] {
            window.collectionBehavior = join ? [.canJoinAllSpaces, .fullScreenAuxiliary] : windowBehavior
        }
    }

    private func revealOverlay() {
        hiddenOffHome = false
        guard !hiddenByShortcut else { return }
        if isCollapsed { iconPanel.orderFrontRegardless() } else { showPanels() }
        if overlay.settingsVisible {
            settingsPanel.orderFrontRegardless()
            attachSettingsPanel()
        }
    }

    private func concealOverlay() {
        hiddenOffHome = true
        showTooltip(nil)
        detachControlPanel()
        for window in [panel, controlPanel, iconPanel, settingsPanel] as [NSWindow] {
            window.orderOut(nil)
        }
    }

    /// userInitiated：使用者按「搬到目前的桌面」或點 Dock 叫字幕。啟動、切換釘選時是 false——
    /// 這時若剛好在別的全螢幕 app 上（例如重新安裝時停在全螢幕的 Claude），不該把它當成字幕的家，
    /// 先不設主桌面，等第一次到一般桌面再定。
    /// 在全螢幕上由使用者叫的，則是讓字幕也跟進這個全螢幕，主桌面不變。
    private func setHomeToActiveSpace(userInitiated: Bool = true) {
        let active = Spaces.active
        knownSpaces = Set(Spaces.all()?.map(\.id) ?? [])
        lastActiveSpace = active
        let isFullScreen = active.flatMap { id in Spaces.all()?.first { $0.id == id } }?.isFullScreen ?? false
        if isFullScreen && !userInitiated {
            homeSpace = nil
            log.info("釘選：在全螢幕桌面上啟動，主桌面等到了一般桌面再定")
        } else if let active, isFullScreen, homeSpace != nil {
            companionSpaces.insert(active)
            log.info("釘選：字幕加到這個全螢幕（桌面 \(active)）")
        } else {
            homeSpace = active
            log.info("釘選：主桌面 = \(active.map(String.init) ?? "?")")
        }
    }

    /// 控制列（子視窗）對齊字幕下方。系統拖曳跨桌面時子視窗偶爾會跟歪（使用者截圖），
    /// 字幕每次移動、換桌面後都以字幕的位置為準重新擺一次。
    private func realignControlPanel() {
        guard !isCollapsed, !isLayingOut else { return }
        let frame = panel.frame
        let expected = NSRect(x: frame.minX, y: frame.minY - controlHeight,
                              width: frame.width, height: controlHeight)
        guard controlPanel.frame != expected else { return }
        controlPanel.setFrame(expected, display: true)
        if panel.isVisible { showPanels() }
        log.info("控制列重新對齊字幕")
    }

    /// 把視窗搬到目前的桌面。orderOut＋orderFront 實測沒用：.managed 視窗會記得自己的桌面，
    /// 重新排出來還是回到原桌面。改成暫時加入所有桌面（此時它也在目前桌面），排到前面後
    /// 再改回 .managed，視窗就留在當下這個桌面。改回要等一下，讓視窗伺服器先套用前一個設定。
    private func bringToActiveSpace(_ windows: [NSWindow], order: () -> Void) {
        for window in windows {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        }
        order()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            for window in windows {
                window.collectionBehavior = self.windowBehavior
            }
        }
    }

    /// 把整組視窗搬到目前的桌面。指揮中心拖不方便、或忘了字幕在哪個桌面時用。
    @objc private func moveToCurrentSpace() {
        hiddenByShortcut = false
        if overlay.pinnedOnTop {
            // 釘選：目前桌面變成主桌面（在全螢幕上則是讓字幕跟進這個全螢幕）。
            setHomeToActiveSpace()
            if let active = Spaces.active, companionSpaces.contains(active) {
                updatePinnedVisibility()
                return
            }
            setJoinAllSpaces(false)
            hiddenOffHome = false
        }
        if isCollapsed {
            bringToActiveSpace([iconPanel]) { self.iconPanel.orderFrontRegardless() }
        } else {
            bringToActiveSpace([panel, controlPanel]) { self.showPanels() }
        }
        // 看 settingsVisible 而不是 isVisible：釘選時在別的桌面被收起來的設定視窗也要一起搬。
        if overlay.settingsVisible {
            bringToActiveSpace([settingsPanel]) {
                self.settingsPanel.orderFrontRegardless()
                self.attachSettingsPanel()
            }
        }
        log.info("搬到目前的桌面")
    }

    @objc private func showSettingsFromMenu() { showSettings() }

    /// 一般 app 會在選單列顯示自己的選單。點 Dock 圖示讓 app 變成作用中時，
    /// 至少要有設定和結束可以按（⌘, 與 ⌘Q 也靠這裡）。
    private func makeMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu

        let settings = NSMenuItem(title: "設定…", action: #selector(showSettingsFromMenu),
                                  keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        for item in windowMenuItems() { appMenu.addItem(item) }
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "結束即時字幕", action: #selector(quitFromMenu),
                              keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        NSApp.mainMenu = main
    }

    /// 選單列、Dock 選單、App 選單共用的「顯示／搬到目前桌面」。
    private func windowMenuItems() -> [NSMenuItem] {
        let show = NSMenuItem(title: "顯示字幕視窗", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        let move = NSMenuItem(title: "搬到目前的桌面", action: #selector(moveToCurrentSpace),
                              keyEquivalent: "")
        move.target = self
        return [show, move]
    }

    /// 字幕面板為了 ⌘C 會在被點時暫時拿走鍵盤；游標一離開 app 就還回去，
    /// 這樣回到影片上按空白鍵還是給播放器，不必先點一下影片。
    private func releaseKeyboard() {
        // 只有懸浮字幕模式需要：那時 app 不是作用中，字幕卻攔著鍵盤。
        // 一般視窗模式下 app 是作用中的，鍵盤本來就該在這裡，使用者點別的 app 就會交出去。
        guard overlay.pinnedOnTop, panel.isKeyWindow, !isCollapsed,
              panel.isOnActiveSpace else { return }
        surrenderKeyboard()
        log.info("字幕面板交還鍵盤（之後 key=\(panel.isKeyWindow)）")
    }

    /// 沒有「交出 key」的公開 API。原本把字幕面板 orderOut 再排回來，但收起的那一瞬間畫面會閃一下（v0.1.50 回報）。
    /// 改成讓一個看不見的視窗先接走 key、再把它收起：收起的是 key window，鍵盤一樣回到作用中的 App，
    /// 字幕本身從頭到尾都沒離開畫面。
    private func surrenderKeyboard() {
        // 暫時不讓字幕面板成為 key，免得 AppKit 收起隱形視窗後又把 key 交回給它。
        (panel as? CaptionPanel)?.keyAllowed = false
        keyboardSink.orderFrontRegardless()
        keyboardSink.makeKey()
        keyboardSink.orderOut(nil)
        (panel as? CaptionPanel)?.keyAllowed = true
    }

    /// 選單列圖示要反映穿透狀態，否則使用者不知道自己為什麼點不到字幕。
    private func updateStatusIcon() {
        let through = overlay.clickThrough
        statusItem.button?.image = NSImage(
            systemSymbolName: through ? "hand.raised.slash" : "captions.bubble",
            accessibilityDescription: through ? "即時字幕（滑鼠穿透中）" : "即時字幕"
        )
        statusItem.button?.toolTip = through ? "即時字幕 — 滑鼠穿透中" : "即時字幕"
    }

    // MARK: - 選單列

    /// 選單列是備用出口：小圖標被拖到找不到的地方時，還能從這裡叫回字幕。
    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "captions.bubble", accessibilityDescription: "即時字幕"
        )

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
    }

    /// 功能都在字幕條底部的控制面板。隱藏會在原位留下小圖標，
    /// 選單列只是備用。
    private func rebuildMenu() {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()

        for item in windowMenuItems() { menu.addItem(item) }

        let collapseItem = NSMenuItem(
            title: "縮成小圖標", action: #selector(toggleCollapsed), keyEquivalent: ""
        )
        collapseItem.target = self
        collapseItem.state = isCollapsed ? .on : .off
        menu.addItem(collapseItem)

        let clickThrough = NSMenuItem(
            title: "滑鼠穿透字幕", action: #selector(toggleClickThrough), keyEquivalent: ""
        )
        clickThrough.target = self
        clickThrough.state = overlay.clickThrough ? .on : .off
        menu.addItem(clickThrough)

        menu.addItem(.separator())
        let version = NSMenuItem(title: "即時字幕 \(AppVersion.display)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)

        let quit = NSMenuItem(title: "結束", action: #selector(quitFromMenu), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func showPanel() {
        hiddenByShortcut = false
        describePanel("選單「顯示字幕視窗」之前")
        // 釘選而且在別的桌面被收起來時，使用者在這裡叫字幕，就把這裡當成新的主桌面。
        if overlay.pinnedOnTop && hiddenOffHome {
            // 在收起字幕的桌面叫字幕：把字幕搬來這裡。
            moveToCurrentSpace()
            return
        }
        if isCollapsed { expand() } else { showPanels() }
        describePanel("之後")
    }

    /// 開這一輪的逐字稿所在資料夾，並選取當前這一份（有錄音時連同錄音資料夾一起選）。
    /// 選錄音資料夾而不是裡面的 m4a：兩者在同一層，Finder 才只開一個視窗。
    private func revealTranscripts() {
        let urls = [controller.transcriptURL, controller.recordingURL?.deletingLastPathComponent()]
            .compactMap { $0 }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } else {
            let folder = TranscriptWriter.folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }

    /// 透過 overlay 改，RootView 的 onChange 會同步到 NSPanel。
    @objc private func toggleClickThrough() {
        log.info("選單：滑鼠穿透 → \(!overlay.clickThrough)")
        overlay.clickThrough.toggle()
    }

    @objc private func toggleCollapsed() {
        hiddenByShortcut = false
        isCollapsed ? expand() : collapse()
    }

    private func recenter() {
        hiddenByShortcut = false
        positionPanel()
        showPanels()
        describePanel("重新置中後")
    }

    /// 直接開記錄檔，使用者不必去翻路徑。
    private func revealLog() {
        NSWorkspace.shared.open(URL(filePath: LogFile.shared.path))
    }

    /// SMAppService 要求 app 位在 /Applications，而且 bundle id 要穩定。
    /// 回傳變更後是否為開啟。
    private func setLoginItem(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        defer { log.info("登入時自動啟動 = \(service.status == .enabled)") }
        guard enabled != (service.status == .enabled) else { return enabled }
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "無法變更登入項目"
            alert.informativeText = error.localizedDescription
                + "\n\n這項功能需要 app 放在 /Applications 底下，可執行 tools/install.sh 安裝。"
            alert.runModal()
        }
        return service.status == .enabled
    }

    @objc private func quitFromMenu() { quit() }

    private func quit() {
        Task {
            await controller.stopRecording()
            await controller.stop()
            NSApp.terminate(nil)
        }
    }
}

extension AppDelegate {
    /// 點 Dock 圖示：字幕收著或被關掉時叫回來。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    /// Dock 圖示的右鍵選單。
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for item in windowMenuItems() { menu.addItem(item) }
        return menu
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuildMenu() }
    }
}

/// 字幕面板：可以成為 key window，反白後的 ⌘C、⌘A 才收得到。
///
/// 仍是 nonactivatingPanel：變成 key 不會讓 App 變成作用中、影片播放器也不會退到後面，
/// 只是鍵盤暫時給這裡，游標離開後由 AppDelegate.releaseKeyboard 還回去。
/// 無邊框視窗預設 canBecomeKey 是 false，所以要子類別。
final class CaptionPanel: NSPanel {
    /// 交還鍵盤的那一刻暫時關掉，見 AppDelegate.surrenderKeyboard。
    var keyAllowed = true
    override var canBecomeKey: Bool { keyAllowed }
}

/// 無邊框、可以成為 key 的面板，給 AppDelegate.keyboardSink 用。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

extension AppDelegate: NSWindowDelegate {
    /// 設定視窗關閉（點外面、齒輪、縮小）時，控制列的齒輪按鈕要跟著取消亮起。
    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if (notification.object as? NSPanel) === settingsPanel {
                overlay.recordingShortcut = nil
                detachSettingsPanel()
                overlay.settingsVisible = false
            }
        }
    }
}

/// 字幕外觀狀態。放在 AppDelegate 擁有的物件裡，而不是 View 的 @State，
/// 這樣選單列和控制面板改的是同一份，兩個視窗也都看得到。
@Observable
@MainActor
final class OverlayState {
    var clickThrough = false
    /// 設定視窗是否開著。控制列的齒輪按鈕據此亮起。
    var settingsVisible = false
    /// 登入時自動啟動。真正的狀態在 SMAppService，這裡是給設定畫面顯示用的副本。
    var loginItemEnabled = false

    /// 釘選在最上層。關掉時字幕是一般視窗，可以放到其他 app 後面。
    var pinnedOnTop: Bool {
        didSet {
            UserDefaults.standard.set(pinnedOnTop, forKey: Keys.pinned)
            onPinnedChange?(pinnedOnTop)
        }
    }
    /// 視窗層級是 AppKit 的事，由 AppDelegate 接手。
    @ObservationIgnored var onPinnedChange: ((Bool) -> Void)?

    /// 隱藏／顯示字幕、開關設定的快捷鍵。各存成 JSON。
    var toggleShortcut: ToggleShortcut {
        didSet { saveShortcut(toggleShortcut, for: .toggleOverlay) }
    }
    var settingsShortcut: ToggleShortcut {
        didSet { saveShortcut(settingsShortcut, for: .toggleSettings) }
    }
    @ObservationIgnored var onShortcutChange: ((ShortcutAction, ToggleShortcut) -> Void)?
    /// 設定視窗正在錄製哪個動作的快捷鍵；nil 表示沒在錄。
    var recordingShortcut: ShortcutAction? {
        didSet {
            guard recordingShortcut != oldValue else { return }
            onRecordingChange?(recordingShortcut)
        }
    }
    @ObservationIgnored var onRecordingChange: ((ShortcutAction?) -> Void)?
    /// 修飾鍵＋一般鍵的組合被別的 app 或系統佔用、註冊失敗的動作。
    var failedShortcuts: Set<ShortcutAction> = []

    func shortcut(for action: ShortcutAction) -> ToggleShortcut {
        switch action {
        case .toggleOverlay: toggleShortcut
        case .toggleSettings: settingsShortcut
        }
    }

    func setShortcut(_ shortcut: ToggleShortcut, for action: ShortcutAction) {
        switch action {
        case .toggleOverlay: toggleShortcut = shortcut
        case .toggleSettings: settingsShortcut = shortcut
        }
    }

    private func saveShortcut(_ shortcut: ToggleShortcut, for action: ShortcutAction) {
        let key = action == .toggleOverlay ? Keys.toggleShortcutV2 : Keys.settingsShortcut
        if let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: key)
        }
        onShortcutChange?(action, shortcut)
    }

    static let defaultBackgroundOpacity = 0.78
    static let defaultTextOpacity = 1.0
    static let defaultControlOpacity = 1.0
    static let defaultFontSize = 17.0
    /// 游標離開時：背景全透明、文字退到 20%，淡但還讀得到。
    static let defaultFadedBackgroundOpacity = 0.0
    static let defaultFadedTextOpacity = 0.2

    /// 字幕底色的不透明度，0 是完全透明。
    var backgroundOpacity: Double {
        didSet { UserDefaults.standard.set(backgroundOpacity, forKey: Keys.background) }
    }
    /// 字幕文字的不透明度。下限 0.2，避免調到看不見又以為字幕壞了。
    var textOpacity: Double {
        didSet { UserDefaults.standard.set(textOpacity, forKey: Keys.text) }
    }
    /// 控制面板整體的不透明度。下限 0.3：再低就找不到按鈕在哪了。
    var controlOpacity: Double {
        didSet { UserDefaults.standard.set(controlOpacity, forKey: Keys.control) }
    }

    /// 原文字級；譯文比它大 3 pt。
    var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: Keys.fontSize) }
    }
    /// 字幕同時顯示幾段定稿的泡泡（不含辨識中那句）。
    var bubbleCount: Double {
        didSet { UserDefaults.standard.set(bubbleCount, forKey: Keys.bubbleCount) }
    }
    /// 最新一段泡泡的底色不透明度，往前每一段減半。沒有面板底框，字要靠泡泡底色襯著才讀得到，
    /// 所以預設比舊的「最新一行高光」（0.28）深。
    var bubbleOpacity: Double {
        didSet { UserDefaults.standard.set(bubbleOpacity, forKey: Keys.bubbleOpacity) }
    }
    static let defaultBubbleCount = 2.0
    static let defaultBubbleOpacity = 0.6

    /// 游標離開時的字幕背景與文字不透明度。
    var fadedBackgroundOpacity: Double {
        didSet { UserDefaults.standard.set(fadedBackgroundOpacity, forKey: Keys.fadedBackground) }
    }
    var fadedTextOpacity: Double {
        didSet { UserDefaults.standard.set(fadedTextOpacity, forKey: Keys.fadedText) }
    }

    private enum Keys {
        static let background = "captionBackgroundOpacity"
        static let text = "captionTextOpacity"
        static let control = "controlPanelOpacity"
        static let fade = "fadeWhenPointerAway"
        static let pinned = "pinnedOnTop"
        static let fontSize = "captionFontSize"
        static let fadedBackground = "fadedBackgroundOpacity"
        static let fadedText = "fadedTextOpacity"
        static let bubbleCount = "bubbleCount"
        static let bubbleOpacity = "bubbleOpacity"
        /// v0.1.45–0.1.47 的舊格式（只有「連按兩下哪個修飾鍵」的字串），讀進來轉換。
        static let toggleShortcut = "toggleShortcut"
        static let toggleShortcutV2 = "toggleShortcutV2"
        static let settingsShortcut = "settingsShortcut"
    }

    init() {
        let defaults = UserDefaults.standard
        backgroundOpacity = defaults.object(forKey: Keys.background) as? Double
            ?? Self.defaultBackgroundOpacity
        textOpacity = defaults.object(forKey: Keys.text) as? Double
            ?? Self.defaultTextOpacity
        controlOpacity = defaults.object(forKey: Keys.control) as? Double
            ?? Self.defaultControlOpacity
        fadeWhenPointerAway = defaults.object(forKey: Keys.fade) as? Bool ?? true
        // 預設開：維持原本浮在最上層的行為。
        pinnedOnTop = defaults.object(forKey: Keys.pinned) as? Bool ?? true
        fontSize = defaults.object(forKey: Keys.fontSize) as? Double ?? Self.defaultFontSize
        fadedBackgroundOpacity = defaults.object(forKey: Keys.fadedBackground) as? Double
            ?? Self.defaultFadedBackgroundOpacity
        fadedTextOpacity = defaults.object(forKey: Keys.fadedText) as? Double
            ?? Self.defaultFadedTextOpacity
        bubbleCount = defaults.object(forKey: Keys.bubbleCount) as? Double ?? Self.defaultBubbleCount
        bubbleOpacity = defaults.object(forKey: Keys.bubbleOpacity) as? Double
            ?? Self.defaultBubbleOpacity
        toggleShortcut = defaults.data(forKey: Keys.toggleShortcutV2)
            .flatMap { try? JSONDecoder().decode(ToggleShortcut.self, from: $0) }
            ?? defaults.string(forKey: Keys.toggleShortcut).flatMap(ToggleShortcut.migrate)
            ?? .standard
        settingsShortcut = defaults.data(forKey: Keys.settingsShortcut)
            .flatMap { try? JSONDecoder().decode(ToggleShortcut.self, from: $0) }
            ?? .settingsDefault
    }

    /// 游標是否在字幕或控制面板上。由 AppDelegate 輪詢游標位置更新，不存檔。
    /// 看影片時游標不在上面，字幕就退到最淡，盡量不擋畫面；
    /// 游標移到控制列（或已亮著時留在字幕上）才回到滑桿設定的明暗度，見 `updatePointerInside()`。
    var pointerInside = true

    /// 「游標離開時退淡」開關。有人看影片時想一直看清楚字幕，所以做成可關。
    var fadeWhenPointerAway: Bool {
        didSet { UserDefaults.standard.set(fadeWhenPointerAway, forKey: Keys.fade) }
    }

    /// 退淡是否正在生效。
    private var faded: Bool { fadeWhenPointerAway && !pointerInside }

    /// 畫面實際使用的值：游標在 app 上（或關了退淡）時用一般設定，
    /// 否則用退淡設定。取 min：退淡設定調得比一般設定還深時，「變淡」不該反而變深。
    var displayedBackgroundOpacity: Double {
        faded ? min(backgroundOpacity, fadedBackgroundOpacity) : backgroundOpacity
    }
    var displayedTextOpacity: Double {
        faded ? min(textOpacity, fadedTextOpacity) : textOpacity
    }

    /// iCloud 同步套用了另一台 Mac 的設定後重讀。逐項比對再指定：didSet 會回寫 UserDefaults、
    /// 釘選還會重建視窗，值沒變就不要碰。
    func reloadFromDefaults() {
        let fresh = OverlayState()
        if backgroundOpacity != fresh.backgroundOpacity { backgroundOpacity = fresh.backgroundOpacity }
        if textOpacity != fresh.textOpacity { textOpacity = fresh.textOpacity }
        if controlOpacity != fresh.controlOpacity { controlOpacity = fresh.controlOpacity }
        if fontSize != fresh.fontSize { fontSize = fresh.fontSize }
        if fadeWhenPointerAway != fresh.fadeWhenPointerAway { fadeWhenPointerAway = fresh.fadeWhenPointerAway }
        if fadedBackgroundOpacity != fresh.fadedBackgroundOpacity {
            fadedBackgroundOpacity = fresh.fadedBackgroundOpacity
        }
        if fadedTextOpacity != fresh.fadedTextOpacity { fadedTextOpacity = fresh.fadedTextOpacity }
        if bubbleCount != fresh.bubbleCount { bubbleCount = fresh.bubbleCount }
        if bubbleOpacity != fresh.bubbleOpacity { bubbleOpacity = fresh.bubbleOpacity }
        if toggleShortcut != fresh.toggleShortcut { toggleShortcut = fresh.toggleShortcut }
        if settingsShortcut != fresh.settingsShortcut { settingsShortcut = fresh.settingsShortcut }
        if pinnedOnTop != fresh.pinnedOnTop { pinnedOnTop = fresh.pinnedOnTop }
    }

    func resetAppearance() {
        backgroundOpacity = Self.defaultBackgroundOpacity
        textOpacity = Self.defaultTextOpacity
        controlOpacity = Self.defaultControlOpacity
        fontSize = Self.defaultFontSize
        fadedBackgroundOpacity = Self.defaultFadedBackgroundOpacity
        fadedTextOpacity = Self.defaultFadedTextOpacity
        bubbleCount = Self.defaultBubbleCount
        bubbleOpacity = Self.defaultBubbleOpacity
    }
}

/// 控制面板上需要 AppKit 才做得到的動作，由 AppDelegate 提供。
struct PanelActions {
    var recenter: () -> Void
    var revealTranscripts: () -> Void
    var revealLog: () -> Void
    /// 打開或關閉設定視窗。
    var toggleSettings: () -> Void
    var quit: () -> Void
    /// 拖曳控制列：開始時記下位置，之後傳入相對於起點的螢幕位移。
    var beginDrag: () -> Void
    var drag: (CGSize) -> Void
    /// 控制面板內容的自然高度。
    var contentHeightChanged: (CGFloat) -> Void
    /// 字幕和控制面板都收起來，縮成小圖標，圖標出現在隱藏按鈕的位置。
    var collapse: () -> Void
    /// 隱藏按鈕在控制面板內容裡的位置。
    var hideButtonFrameChanged: (CGRect) -> Void
    /// 在滑鼠旁顯示按鈕提示；nil 收起。
    var tooltip: (String?) -> Void
    /// 開關錄音鈕上方的命名泡泡；在泡泡裡按「開始錄音」才真的開始錄。
    var toggleRecordingPrompt: () -> Void
    /// 錄音鈕在控制面板內容裡的位置。
    var recordButtonFrameChanged: (CGRect) -> Void
    /// 按了開始字幕：從播放鈕上方冒出逐字稿命名泡泡。字幕照樣馬上開始。
    var showTranscriptPrompt: () -> Void
    /// 播放鈕在控制面板內容裡的位置。
    var playButtonFrameChanged: (CGRect) -> Void
}

/// 包一層是為了把 overlay 的穿透狀態同步到字幕的 NSPanel。
private struct RootView: View {
    let controller: CaptionController
    @Bindable var overlay: OverlayState
    let actions: CaptionPanelActions
    let setClickThrough: (Bool) -> Void

    var body: some View {
        CaptionOverlayView(controller: controller, overlay: overlay, actions: actions)
            .onChange(of: overlay.clickThrough) { _, newValue in setClickThrough(newValue) }
    }
}

@main
enum LiveCaptionApp {
    /// NSApplication.delegate 是 weak，所以 delegate 必須有個活得夠久的強引用。
    private nonisolated(unsafe) static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--split-test") {
            let path = index + 1 < arguments.count ? arguments[index + 1] : ""
            exit(SelfTest.splitSentences(transcriptPath: path))
        }
        if let index = arguments.firstIndex(of: "--selftest") {
            // 非 tty 時 stdout 會整段緩衝，進度訊息要即時看得到。
            setvbuf(stdout, nil, _IONBF, 0)
            let path = index + 1 < arguments.count ? arguments[index + 1] : ""
            let source = arguments.count > index + 2 ? arguments[index + 2] : "en-US"
            let target = arguments.count > index + 3 ? arguments[index + 3] : "zh-Hant"
            Task.detached {
                let code = await SelfTest.run(audioPath: path,
                                              sourceIdentifier: source,
                                              targetIdentifier: target)
                exit(code)
            }
            // 不能用 semaphore 擋著 main thread：Translation framework 走 XPC，
            // 回呼要排進 main queue 才跑得動，擋住就是死鎖。
            // dispatchMain() 讓 main queue 持續服務，由上面的 exit() 結束程序。
            dispatchMain()
        }

        // 要在 AppDelegate（以及它擁有的 OverlayState）建立前先拉一次 iCloud 上的設定，
        // 初始化讀 UserDefaults 時才會是另一台 Mac 最新的值，不用開起來再跳一次。
        SettingsSync.shared.syncNow()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        // .regular：一般 app，出現在 Dock，可以用指揮中心把視窗拖到別的桌面。
        // 視窗仍是 nonactivatingPanel，點字幕不會搶走影片的焦點。
        app.setActivationPolicy(.regular)
        app.run()
    }
}
