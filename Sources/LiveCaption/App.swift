import AppKit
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
    /// 按鈕提示浮窗：獨立視窗才能浮出控制列範圍、跟著滑鼠走。
    private var tooltipPanel: NSPanel!
    private var tooltipHost: NSHostingView<TooltipView>!
    /// 提示顯示時，每幀把它搬到游標上方。
    private var tooltipTimer: Timer?
    /// 隱藏按鈕在控制面板內容裡的位置（SwiftUI 座標，左上為原點）。
    private var hideButtonRect: CGRect?
    private let iconSize: CGFloat = 44
    private var statusItem: NSStatusItem!
    private let controller = CaptionController()
    /// 穿透、透明度的唯一狀態來源。控制列和選單列都改這裡，兩邊才不會不同步。
    private let overlay = OverlayState()
    private let log = AppLog("ui")

    /// 字幕條的固定高度。內容超過就從頂端裁掉——最新的字幕在底部，
    /// 被裁掉的是本來就該淡出的舊句子。
    private let panelHeight: CGFloat = 400
    /// 控制面板的高度由 SwiftUI 內容回報（打開設定列會變高）。
    private var controlHeight: CGFloat = 36
    /// 開始拖曳時控制面板的位置；拖曳中的位移都相對於它。
    private var dragOrigin: NSPoint?
    /// 開始拖曳時小圖標的位置。
    private var iconDragOrigin: NSPoint?
    /// 輪詢游標位置，決定字幕要不要退淡。
    private var pointerTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        makePanels()
        makeStatusItem()
        positionPanel()
        showPanels()
        startPointerTracking()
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - 字幕視窗

    private func makeOverlayPanel(height: CGFloat) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: height),
            // nonactivatingPanel：點字幕不會讓你正在看的影片失焦。
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        return panel
    }

    private func makePanels() {
        panel = makeOverlayPanel(height: panelHeight)
        controlPanel = makeOverlayPanel(height: controlHeight)

        let actions = PanelActions(
            recenter: { [weak self] in self?.recenter() },
            revealTranscripts: { [weak self] in self?.revealTranscripts() },
            revealLog: { [weak self] in self?.revealLog() },
            toggleLoginItem: { [weak self] in self?.toggleLoginItem() ?? false },
            quit: { [weak self] in self?.quit() },
            beginDrag: { [weak self] in self?.dragOrigin = self?.controlPanel.frame.origin },
            drag: { [weak self] offset in
                guard let self, let origin = dragOrigin else { return }
                layout(at: NSPoint(x: origin.x + offset.width, y: origin.y + offset.height))
            },
            contentHeightChanged: { [weak self] height in self?.setControlHeight(height) },
            collapse: { [weak self] in self?.collapse() },
            hideButtonFrameChanged: { [weak self] rect in self?.hideButtonRect = rect },
            tooltip: { [weak self] text in self?.showTooltip(text) }
        )

        // 空的 sizingOptions：不讓 SwiftUI 內容去驅動視窗大小。
        // 預設會依 intrinsicContentSize 調整視窗，和固定高度的字幕條互相
        // 拉扯，實測會把視窗撐到 2712 點高並讓 origin.y 變負跑出螢幕。
        let captionHost = NSHostingView(rootView: RootView(
            controller: controller,
            overlay: overlay,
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

        tooltipPanel = makeOverlayPanel(height: 24)
        // 提示框自己不能接滑鼠，否則它蓋到按鈕時會搶走 hover、開始閃爍。
        tooltipPanel.ignoresMouseEvents = true
        tooltipHost = NSHostingView(rootView: TooltipView(text: ""))
        // 提示框要量自己的大小，必須留著 intrinsicContentSize；
        // 設成 [] 的話 fittingSize 永遠是 0x0，提示框就是個看不見的空視窗。
        // 視窗大小仍由 showTooltip 自己設定。
        tooltipHost.sizingOptions = [.intrinsicContentSize]
        tooltipPanel.contentView = tooltipHost
    }

    /// 按鈕中心點相對於控制面板左下角的位移（AppKit 座標，y 往上）。
    /// 控制面板高度會變（設定列），但按鈕在最底下那一列，離底邊的距離不變。
    private var hideButtonOffset: CGVector {
        guard let rect = hideButtonRect,
              let height = controlPanel.contentView?.bounds.height else {
            return CGVector(dx: 16 + iconSize / 2, dy: 18)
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
        hidePanels()
        iconPanel.orderFrontRegardless()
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
        showPanels()
        log.info("從小圖標恢復")
    }

    /// 擺在主畫面底部置中，距離底部留一點空間避開 Dock。
    private func positionPanel() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = min(900, visible.width * 0.72)
        controlPanel.setFrame(
            NSRect(x: visible.midX - width / 2, y: visible.minY + 24,
                   width: width, height: controlHeight),
            display: false
        )
        layout(at: controlPanel.frame.origin)
    }

    /// 以控制面板左下角為基準，控制面板在下、字幕緊貼在它上面。
    /// 兩個視窗的位置都只從這裡算，拖曳時才會一起移動、不會錯開。
    private func layout(at origin: NSPoint) {
        let width = controlPanel.frame.width
        controlPanel.setFrame(
            NSRect(x: origin.x, y: origin.y, width: width, height: controlHeight),
            display: true
        )
        panel.setFrame(
            NSRect(x: origin.x, y: origin.y + controlHeight, width: width, height: panelHeight),
            display: true
        )
    }

    /// 控制面板內容變高（打開設定列）時，底邊不動、往上長，字幕跟著往上推。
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
    }

    private func hidePanels() {
        showTooltip(nil)
        panel.orderOut(nil)
        controlPanel.orderOut(nil)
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
            MainActor.assumeIsolated { self?.updatePointerInside() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func updatePointerInside() {
        let mouse = NSEvent.mouseLocation
        var inside = false
        if !isCollapsed && controlPanel.isVisible {
            // 字幕視窗固定 400 點高、內容貼底，只算有字幕的那一段。
            let frame = panel.frame
            let height = min(overlay.captionContentHeight, frame.height)
            let caption = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
            inside = caption.contains(mouse) || controlPanel.frame.contains(mouse)
        }
        if inside != overlay.pointerInside {
            overlay.pointerInside = inside
        }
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

        let show = NSMenuItem(title: "顯示字幕視窗", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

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
        describePanel("選單「顯示字幕視窗」之前")
        if isCollapsed { expand() } else { showPanels() }
        describePanel("之後")
    }

    /// 開這一輪的逐字稿所在資料夾，並選取當前這一份。
    private func revealTranscripts() {
        if let url = controller.transcriptURL,
           FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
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
        isCollapsed ? expand() : collapse()
    }

    private func recenter() {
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
    private func toggleLoginItem() -> Bool {
        let service = SMAppService.mainApp
        defer { log.info("登入時自動啟動 = \(service.status == .enabled)") }
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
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
            await controller.stop()
            NSApp.terminate(nil)
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuildMenu() }
    }
}

/// 字幕外觀狀態。放在 AppDelegate 擁有的物件裡，而不是 View 的 @State，
/// 這樣選單列和控制面板改的是同一份，兩個視窗也都看得到。
@Observable
@MainActor
final class OverlayState {
    var clickThrough = false

    static let defaultBackgroundOpacity = 0.78
    static let defaultTextOpacity = 1.0
    static let defaultControlOpacity = 1.0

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

    private enum Keys {
        static let background = "captionBackgroundOpacity"
        static let text = "captionTextOpacity"
        static let control = "controlPanelOpacity"
        static let fade = "fadeWhenPointerAway"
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
    }

    /// 游標是否在字幕或控制面板上。由 AppDelegate 輪詢游標位置更新，不存檔。
    /// 看影片時游標不在上面，字幕就退到最淡，盡量不擋畫面；
    /// 游標移過來（要操作或要讀）才回到滑桿設定的明暗度。
    var pointerInside = true
    /// 字幕內容實際佔的高度（從字幕視窗底邊往上算）。字幕視窗固定 400 點高，
    /// 上半部大多是透明的空白，游標經過那裡不該算「碰到 app」。
    var captionContentHeight: CGFloat = 0

    /// 游標離開時的文字不透明度：沿用滑桿下限，淡但還讀得到。
    static let idleTextOpacity = 0.2

    /// 「游標離開時退淡」開關。有人看影片時想一直看清楚字幕，所以做成可關。
    var fadeWhenPointerAway: Bool {
        didSet { UserDefaults.standard.set(fadeWhenPointerAway, forKey: Keys.fade) }
    }

    /// 退淡是否正在生效。
    private var faded: Bool { fadeWhenPointerAway && !pointerInside }

    /// 畫面實際使用的值：游標在 app 上（或關了退淡）時用設定值，
    /// 否則背景全透明、文字退到下限。
    var displayedBackgroundOpacity: Double { faded ? 0 : backgroundOpacity }
    var displayedTextOpacity: Double {
        faded ? min(textOpacity, Self.idleTextOpacity) : textOpacity
    }

    func resetOpacity() {
        backgroundOpacity = Self.defaultBackgroundOpacity
        textOpacity = Self.defaultTextOpacity
        controlOpacity = Self.defaultControlOpacity
    }
}

/// 控制面板上需要 AppKit 才做得到的動作，由 AppDelegate 提供。
struct PanelActions {
    var recenter: () -> Void
    var revealTranscripts: () -> Void
    var revealLog: () -> Void
    /// 回傳切換後是否為開啟。
    var toggleLoginItem: () -> Bool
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
}

/// 包一層是為了把 overlay 的穿透狀態同步到字幕的 NSPanel。
private struct RootView: View {
    let controller: CaptionController
    @Bindable var overlay: OverlayState
    let setClickThrough: (Bool) -> Void

    var body: some View {
        CaptionOverlayView(controller: controller, overlay: overlay)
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
        if let index = arguments.firstIndex(of: "--paragraph-test") {
            setvbuf(stdout, nil, _IONBF, 0)
            let path = index + 1 < arguments.count ? arguments[index + 1] : ""
            Task.detached {
                exit(await SelfTest.paragraphs(transcriptPath: path))
            }
            dispatchMain()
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

        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        // .accessory：不佔 Dock、不搶焦點，只在選單列現身。
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
