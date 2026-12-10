import AppKit
import ServiceManagement
import SwiftUI

/// 字幕下方的控制面板，住在自己的 NSPanel 裡。
///
/// 和字幕分成兩個視窗，是為了讓「滑鼠穿透」只作用在字幕上：
/// NSWindow.ignoresMouseEvents 是整個視窗一起的，同一個視窗做不到
/// 「字幕穿透、按鈕照樣能按」。
struct ControlPanelView: View {

    @Bindable var controller: CaptionController
    @Bindable var overlay: OverlayState
    var actions: PanelActions

    @State private var loginItemEnabled = SMAppService.mainApp.status == .enabled
    @State private var showSettings = false
    /// 滑鼠正停在哪個控制列按鈕上（用 help 文字當識別）。
    @State private var hoveredHelp: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showSettings {
                settingsRow
            }
            controlBar
        }
        // 取自然高度，回報給 AppDelegate 調整視窗高度（往上長、底邊不動）。
        // 整個控制面板一起淡化（含設定列），拉滑桿時當場看得到效果。
        .opacity(overlay.controlOpacity)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            actions.contentHeightChanged(height)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(.easeOut(duration: 0.1), value: hoveredHelp)
        .onHover { inside in
            if !inside {
                hoveredHelp = nil
                actions.tooltip(nil)
            }
        }
    }

    // MARK: - 控制列

    private var controlBar: some View {
        HStack(spacing: 6) {
            // 字幕
            button(controller.isRunning ? "stop.fill" : "play.fill",
                   help: controller.isRunning ? "停止字幕" : "開始字幕") {
                Task { await controller.toggle() }
            }
            sourceButton
            button("character.bubble",
                   help: translationHelp,
                   isOn: controller.translationActive,
                   enabled: controller.source.needsTranslation) {
                let next = !controller.translationEnabled
                Task { await controller.setTranslationEnabled(next) }
            }

            divider

            // 內容
            button("doc.on.doc", help: "複製畫面上的字幕") {
                copyToPasteboard(controller.visibleTranscriptText())
            }
            button("doc.on.clipboard", help: "複製這一輪的全部字幕") {
                copyToPasteboard(controller.fullTranscriptText())
            }
            button("eraser", help: "清除字幕") { controller.clear() }
            button("folder", help: "打開逐字稿資料夾") { actions.revealTranscripts() }

            divider

            // 視窗
            button(overlay.clickThrough ? "hand.raised.slash" : "hand.raised",
                   help: overlay.clickThrough
                       ? "滑鼠穿透字幕：開（控制列不受影響）"
                       : "滑鼠穿透字幕：關（開啟後點擊會穿過字幕）",
                   isOn: overlay.clickThrough) {
                overlay.clickThrough.toggle()
            }
            button("slider.horizontal.3", help: showSettings ? "收起設定" : "設定（透明度）",
                   isOn: showSettings) {
                showSettings.toggle()
            }
            button("arrow.down.to.line.compact", help: "移回螢幕底部置中") { actions.recenter() }

            divider

            // App
            button("person.crop.circle.badge.clock",
                   help: loginItemEnabled ? "登入時自動啟動：開" : "登入時自動啟動：關",
                   isOn: loginItemEnabled) {
                loginItemEnabled = actions.toggleLoginItem()
            }
            button("doc.text.magnifyingglass", help: "打開記錄檔") { actions.revealLog() }

            Spacer(minLength: 8)
            Text("\(AppVersion.display) · 按住空白處拖曳可移動")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                .allowsHitTesting(false)
            // 隱藏（取代原本的關閉）：縮成小圖標，圖標留在這顆按鈕的位置，原地點一下就恢復。
            button("eye.slash", help: "隱藏字幕和控制列，縮成小圖標（點圖標恢復）") {
                actions.collapse()
            }
            // 回報按鈕在視窗裡的位置：小圖標要出現在這顆按鈕原本的地方。
            // .global 在 NSHostingView 裡就是視窗內容的座標（左上為原點）。
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                actions.hideButtonFrameChanged(rect)
            }
            button("power", help: "結束即時字幕") { actions.quit() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background { WindowDragArea(actions: actions) }
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 9))
        // 可能在別處（例如系統設定）被改掉，每次出現都重讀一次。
        .onAppear { loginItemEnabled = SMAppService.mainApp.status == .enabled }
    }

    // MARK: - 設定

    private var settingsRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "slider.horizontal.3")
                .foregroundStyle(.white.opacity(0.7))
            opacitySlider("字幕背景", value: $overlay.backgroundOpacity, range: 0...1)
            opacitySlider("字幕文字", value: $overlay.textOpacity, range: 0.2...1)
            opacitySlider("控制面板", value: $overlay.controlOpacity, range: 0.3...1)
            // 不用 .help：nonactivatingPanel 不會顯示系統 tooltip，文字直接寫清楚。
            Toggle("游標離開時變淡", isOn: $overlay.fadeWhenPointerAway)
                .toggleStyle(.checkbox)
                .fixedSize()
            Spacer(minLength: 8)
            Button("重設") { overlay.resetOpacity() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.15), in: .rect(cornerRadius: 5))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background { WindowDragArea(actions: actions) }
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 9))
    }

    private func opacitySlider(_ title: String, value: Binding<Double>,
                               range: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Slider(value: value, in: range)
                .controlSize(.small)
                .frame(width: 110)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    // MARK: - 元件

    private var translationHelp: String {
        guard controller.source.needsTranslation else { return "中文語音不需翻譯" }
        return controller.translationEnabled ? "翻譯成中文：開（切換會重啟字幕）" : "翻譯成中文：關（切換會重啟字幕）"
    }

    /// 只有兩種語言，直接做成切換鈕；顯示的是目前在聽的語言。
    private var sourceButton: some View {
        let all = CaptionController.SourceLanguage.allCases
        let current = controller.source
        let next = all[(all.firstIndex(of: current)! + 1) % all.count]
        return button(text: current == .english ? "EN" : "中",
                      help: "目前聽\(current.title)，按一下改聽\(next.title)（會重啟字幕）") {
            Task { await controller.setSource(next) }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.2))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 2)
    }

    private func copyToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 控制列按鈕。
    ///
    /// 提示是自己畫的（TooltipView），不靠 `.help`：系統 tooltip 只在 App 是作用中時才會出現，
    /// 而 nonactivatingPanel 正是讓 LiveCaption 永遠不會變成作用中 App 的設計，
    /// 所以 `.help` 在這裡等於沒有。保留它只是給 VoiceOver 用。
    private func button(_ systemImage: String, help: String,
                        isOn: Bool = false, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        button(content: Image(systemName: systemImage)
                   .font(.system(size: 12, weight: .semibold)),
               help: help, isOn: isOn, enabled: enabled, action: action)
    }

    private func button(text: String, help: String,
                        action: @escaping () -> Void) -> some View {
        button(content: Text(text).font(.system(size: 11, weight: .bold)),
               help: help, isOn: false, enabled: true, action: action)
    }

    /// isOn：開關型按鈕開著時加底色。enabled 為 false 時反灰但仍顯示提示，
    /// 讓人知道為什麼不能按。
    private func button(content: some View, help: String,
                        isOn: Bool, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        let isHovered = hoveredHelp == help
        let fill: Double = isOn ? 0.28 : (isHovered && enabled ? 0.18 : 0)
        return Button(action: action) {
            content
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
                .frame(minWidth: 22, minHeight: 22)
                .padding(.horizontal, 1)
                .background(.white.opacity(fill), in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        // 提示交給 AppDelegate 的提示浮窗，跟著滑鼠移動。
        // 不畫在控制面板裡：控制面板視窗只有控制列這麼高，浮出去的部分會被裁掉。
        // 用 onHover（進出）而不是 onContinuousHover：後者靠 mouseMoved 事件，
        // 而 App 永遠不是作用中的，系統不會送 mouseMoved 進來，提示就永遠不出現。
        // 跟著滑鼠走改由 AppDelegate 用計時器讀游標位置。
        .onHover { inside in
            if inside {
                hoveredHelp = help
                actions.tooltip(help)
            } else if hoveredHelp == help {
                hoveredHelp = nil
                actions.tooltip(nil)
            }
        }
    }
}

/// 拖曳把手：控制列空白處、以及縮小後的小圖標都用它。
///
/// `isMovableByWindowBackground` 對 NSHostingView 沒用（它的
/// mouseDownCanMoveWindow 是 false），而且字幕和控制面板是兩個視窗、
/// 要一起移動，所以自己追蹤滑鼠、把位移交給 AppDelegate 去搬視窗。
/// 用螢幕座標算位移，視窗在拖曳中移動也不會讓座標跟著跳。
///
/// 有 onClick 時，沒拖動（移動不到幾點）就放開算一次點擊。
/// 小圖標需要這個：同一個地方既要能拖、又要點一下就恢復。
struct WindowDragArea: NSViewRepresentable {
    var onBegin: () -> Void
    var onDrag: (CGSize) -> Void
    var onClick: (() -> Void)? = nil

    init(onBegin: @escaping () -> Void, onDrag: @escaping (CGSize) -> Void,
         onClick: (() -> Void)? = nil) {
        self.onBegin = onBegin
        self.onDrag = onDrag
        self.onClick = onClick
    }

    /// 控制面板用：拖動字幕和控制面板。
    init(actions: PanelActions) {
        self.init(onBegin: actions.beginDrag, onDrag: actions.drag)
    }

    func makeNSView(context: Context) -> DragHandleView {
        let view = DragHandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DragHandleView, context: Context) {
        nsView.onBegin = onBegin
        nsView.onDrag = onDrag
        nsView.onClick = onClick
    }

    final class DragHandleView: NSView {
        var onBegin: (() -> Void)?
        var onDrag: ((CGSize) -> Void)?
        var onClick: (() -> Void)?
        private var start: NSPoint?
        private var moved = false
        /// 手會抖，移動小於這個距離仍算點擊。
        private let clickSlop: CGFloat = 3

        /// App 永遠不會是作用中的，沒有這個的話第一下點擊會被吃掉。
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
            moved = false
            onBegin?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let now = NSEvent.mouseLocation
            let offset = CGSize(width: now.x - start.x, height: now.y - start.y)
            if !moved && hypot(offset.width, offset.height) < clickSlop { return }
            moved = true
            onDrag?(offset)
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            if !moved { onClick?() }
        }
    }
}

/// 縮小後的小圖標：橘色底，壓在影片上也一眼找得到；滑鼠移上去變全亮。
/// 拖曳可移動，點一下恢復。
struct CollapsedIconView: View {
    var onBegin: () -> Void
    var onDrag: (CGSize) -> Void
    var onClick: () -> Void

    @State private var hovered = false

    var body: some View {
        Image(systemName: "captions.bubble.fill")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            // 原本是半透明黑底，深色畫面上幾乎看不到、縮小後找不回來。
            // 改用飽和的橘色加白框，跟字幕譯文的暖黃同一色系。
            .background(Color(red: 1.0, green: 0.48, blue: 0.1), in: .circle)
            .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .opacity(hovered ? 1 : 0.85)
            .animation(.easeOut(duration: 0.15), value: hovered)
            .overlay { WindowDragArea(onBegin: onBegin, onDrag: onDrag, onClick: onClick) }
            .onHover { hovered = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("即時字幕（已縮小，點一下恢復）")
    }
}

/// 跟著滑鼠的提示框，住在 AppDelegate 的提示浮窗裡。
struct TooltipView: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.9), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.2)))
    }
}
