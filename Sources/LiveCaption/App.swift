import AppKit
import ServiceManagement
import SwiftUI

/// 用 NSPanel 而不是 SwiftUI 的 Window，因為字幕條需要幾個 Scene API 給不到的特性：
/// 無邊框、背景透明、浮在全螢幕 app 之上、而且點它時不會把前景 app 的焦點搶走。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private let controller = CaptionController()
    private let log = AppLog("ui")

    /// 字幕條的固定高度。內容超過就從頂端裁掉——最新的字幕在底部，
    /// 被裁掉的是本來就該淡出的舊句子。
    private let panelHeight: CGFloat = 400

    func applicationDidFinishLaunching(_ notification: Notification) {
        makePanel()
        makeStatusItem()
        positionPanel()
        panel.orderFrontRegardless()
        log.info("啟動完成 \(AppVersion.display)，記錄檔：\(LogFile.shared.path)")
        describePanel("啟動後")
    }

    /// 診斷用：把字幕視窗到底在哪、看不看得見寫進記錄。
    /// 「點了沒反應」十之八九是它早就在螢幕上，或是跑到可視範圍外了。
    private func describePanel(_ context: String) {
        let frame = panel.frame
        let screens = NSScreen.screens.map { "\($0.frame)" }.joined(separator: " | ")
        log.info("""
            \(context)：visible=\(panel.isVisible) \
            frame=(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))) \
            alpha=\(panel.alphaValue) level=\(panel.level.rawValue) \
            穿透=\(panel.ignoresMouseEvents) 螢幕=[\(screens)]
            """)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - 字幕視窗

    private func makePanel() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: panelHeight),
            // nonactivatingPanel：點字幕不會讓你正在看的影片失焦。
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false

        let root = RootView(
            controller: controller,
            setClickThrough: { [weak self] value in
                self?.panel.ignoresMouseEvents = value
                self?.updateStatusIcon()
                self?.log.info("滑鼠穿透 = \(value)")
            },
            onClose: { [weak self] in self?.panel.orderOut(nil) }
        )
        let hosting = NSHostingView(rootView: root)
        // 空的 sizingOptions：不讓 SwiftUI 內容去驅動視窗大小。
        // 預設會依 intrinsicContentSize 調整視窗，和固定高度的字幕條互相
        // 拉扯，實測會把視窗撐到 2712 點高並讓 origin.y 變負跑出螢幕。
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    /// 擺在主畫面底部置中，距離底部留一點空間避開 Dock。
    private func positionPanel() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = min(900, visible.width * 0.72)
        panel.setFrame(
            NSRect(
                x: visible.midX - width / 2,
                y: visible.minY + 40,
                width: width,
                height: panelHeight
            ),
            display: true
        )
    }


    /// 選單列圖示要反映穿透狀態，否則使用者不知道自己為什麼點不到字幕。
    private func updateStatusIcon() {
        let through = panel.ignoresMouseEvents
        statusItem.button?.image = NSImage(
            systemSymbolName: through ? "hand.raised.slash" : "captions.bubble",
            accessibilityDescription: through ? "即時字幕（滑鼠穿透中）" : "即時字幕"
        )
        statusItem.button?.toolTip = through ? "即時字幕 — 滑鼠穿透中" : "即時字幕"
    }

    // MARK: - 選單列

    /// 選單列是唯一能在「滑鼠穿透」開著時操作字幕的入口，
    /// 沒有它就會把自己鎖在外面。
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

    private func rebuildMenu() {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()

        let toggle = NSMenuItem(
            title: controller.isRunning ? "停止字幕" : "開始字幕",
            action: #selector(toggleCaptions), keyEquivalent: "s"
        )
        toggle.target = self
        menu.addItem(toggle)

        let show = NSMenuItem(title: "顯示字幕視窗", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        menu.addItem(.separator())

        for (index, source) in CaptionController.SourceLanguage.allCases.enumerated() {
            let item = NSMenuItem(title: source.title,
                                  action: #selector(selectSource(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = controller.source == source ? .on : .off
            item.toolTip = "要轉成文字的語音是哪種語言。執行中切換會重新開始字幕。"
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let needsTranslation = controller.source.needsTranslation
        let translate = NSMenuItem(
            title: needsTranslation ? "翻譯成中文" : "翻譯成中文（中文語音不需翻譯）",
            action: needsTranslation ? #selector(toggleTranslation) : nil,
            keyEquivalent: ""
        )
        translate.target = self
        translate.isEnabled = needsTranslation
        translate.state = controller.translationActive ? .on : .off
        translate.toolTip = "關掉就只顯示語音轉出來的原文。執行中切換會重新開始字幕。"
        menu.addItem(translate)

        let copyAll = NSMenuItem(title: "複製全部字幕",
                                 action: #selector(copyAllCaptions), keyEquivalent: "c")
        copyAll.target = self
        menu.addItem(copyAll)

        let transcript = NSMenuItem(title: "打開逐字稿資料夾",
                                    action: #selector(revealTranscripts), keyEquivalent: "")
        transcript.target = self
        menu.addItem(transcript)

        menu.addItem(.separator())

        let clickThrough = NSMenuItem(
            title: "滑鼠穿透字幕", action: #selector(toggleClickThrough), keyEquivalent: ""
        )
        clickThrough.target = self
        clickThrough.state = panel.ignoresMouseEvents ? .on : .off
        menu.addItem(clickThrough)

        let center = NSMenuItem(title: "重新置中", action: #selector(recenter), keyEquivalent: "")
        center.target = self
        menu.addItem(center)

        menu.addItem(.separator())
        let login = NSMenuItem(title: "登入時自動啟動",
                               action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let diagnostics = NSMenuItem(title: "打開記錄檔…",
                                     action: #selector(revealLog), keyEquivalent: "")
        diagnostics.target = self
        menu.addItem(diagnostics)

        menu.addItem(.separator())
        let version = NSMenuItem(title: "即時字幕 \(AppVersion.display)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)

        let quit = NSMenuItem(title: "結束", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func toggleCaptions() {
        log.info("選單：\(controller.isRunning ? "停止" : "開始")字幕")
        panel.orderFrontRegardless()
        Task { await controller.toggle() }
    }

    @objc private func showPanel() {
        describePanel("選單「顯示字幕視窗」之前")
        panel.orderFrontRegardless()
        describePanel("之後")
    }

    @objc private func selectSource(_ sender: NSMenuItem) {
        let all = CaptionController.SourceLanguage.allCases
        guard all.indices.contains(sender.tag) else { return }
        let source = all[sender.tag]
        log.info("選單：來源語言 = \(source.rawValue)")
        Task { await controller.setSource(source) }
    }

    @objc private func toggleTranslation() {
        let next = !controller.translationEnabled
        log.info("選單：翻譯 = \(next)")
        Task { await controller.setTranslationEnabled(next) }
    }

    /// 開這一輪的逐字稿所在資料夾，並選取當前這一份。
    @objc private func revealTranscripts() {
        if let url = controller.transcriptURL,
           FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let folder = TranscriptWriter.folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }

    @objc private func copyAllCaptions() {
        let text = controller.fullTranscriptText()
        guard !text.isEmpty else {
            log.notice("選單：複製全部字幕，但目前沒有內容")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        log.info("選單：複製全部字幕（\(text.count) 字）")
    }

    @objc private func toggleClickThrough() {
        panel.ignoresMouseEvents.toggle()
        updateStatusIcon()
        log.info("選單：滑鼠穿透 = \(panel.ignoresMouseEvents)")
    }

    @objc private func recenter() {
        positionPanel()
        panel.orderFrontRegardless()
        describePanel("重新置中後")
    }

    /// 直接開記錄檔，使用者不必去翻路徑。
    @objc private func revealLog() {
        NSWorkspace.shared.open(URL(filePath: LogFile.shared.path))
    }

    /// SMAppService 要求 app 位在 /Applications，而且 bundle id 要穩定。
    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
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
    }

    @objc private func quit() {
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

/// 包一層是為了讓 `clickThrough` 有個 SwiftUI 的真實狀態來源，
/// 同時把值同步到 NSPanel。
private struct RootView: View {
    let controller: CaptionController
    let setClickThrough: (Bool) -> Void
    let onClose: () -> Void

    @State private var clickThrough = false

    var body: some View {
        CaptionOverlayView(
            controller: controller,
            clickThrough: $clickThrough,
            onClose: onClose
        )
        .onChange(of: clickThrough) { _, newValue in setClickThrough(newValue) }
    }
}

@main
enum LiveCaptionApp {
    /// NSApplication.delegate 是 weak，所以 delegate 必須有個活得夠久的強引用。
    private nonisolated(unsafe) static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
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
