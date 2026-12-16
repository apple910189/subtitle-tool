import AppKit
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

    /// 滑鼠正停在哪個控制列按鈕上（用 help 文字當識別）。
    @State private var hoveredHelp: String?

    var body: some View {
        controlBar
        // 取自然高度，回報給 AppDelegate 調整視窗高度（往上長、底邊不動）。
        // 整個控制面板一起淡化，在設定面板拉滑桿時當場看得到效果。
        .opacity(overlay.controlOpacity)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            actions.contentHeightChanged(height)
        }
        // 不留左右內距：控制列視窗跟字幕面板同寬，左右邊要跟字幕面板切齊。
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
                   help: controller.isRunning ? "停止字幕" : "開始字幕（同時可以為逐字稿命名）") {
                let starting = controller.canStart
                Task { await controller.toggle() }
                // 字幕先開，不等命名：取消或 7 秒沒動作就用預設檔名，字幕不受影響。
                if starting { actions.showTranscriptPrompt() }
            }
            // 回報按鈕位置，逐字稿命名泡泡的箭頭要對準它。
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                actions.playButtonFrameChanged(rect)
            }
            sourceButton
            button("character.bubble",
                   help: translationHelp,
                   isOn: controller.translationActive,
                   enabled: controller.source.needsTranslation) {
                let next = !controller.translationEnabled
                Task { await controller.setTranslationEnabled(next) }
            }
            recordButton
            // 錄音中才出現：暫停／繼續。平常不佔控制列的位置。
            if controller.isRecording {
                button(controller.isRecordingPaused ? "play.circle" : "pause.circle",
                       help: controller.isRecordingPaused
                           ? "繼續錄音"
                           : "暫停錄音（字幕照跑，暫停期間不錄進檔案）",
                       isOn: controller.isRecordingPaused) {
                    controller.toggleRecordingPause()
                }
            }

            divider

            // 內容
            button("doc.on.doc", help: "複製全部字幕紀錄") {
                copyToPasteboard(controller.historyText())
            }
            button("doc.on.clipboard", help: "複製逐字稿") {
                copyToPasteboard(controller.fullTranscriptText())
            }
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
            // 釘選在最上層：常常要切換（看影片時釘選、做別的事時放到後面），從設定移到控制列。
            button(overlay.pinnedOnTop ? "pin.fill" : "pin",
                   help: overlay.pinnedOnTop
                       ? "釘選在最上層：開（浮在所有 app 上，點字幕不會讓影片失焦）"
                       : "釘選在最上層：關（一般視窗，可以放到其他 app 後面）",
                   isOn: overlay.pinnedOnTop) {
                // 切換模式會建新視窗、把這個控制列的內容 view 搬過去；
                // 等這次點擊處理完再換，不要在按鈕動作進行中把 view 從視窗拔走。
                DispatchQueue.main.async { overlay.pinnedOnTop.toggle() }
            }
            button("gearshape", help: overlay.settingsVisible ? "關閉設定" : "設定",
                   isOn: overlay.settingsVisible) {
                actions.toggleSettings()
            }
            // 原本的 arrow.down.to.line 看起來像「下載」，改成螢幕下方三分之一亮起的圖樣。
            button("rectangle.bottomthird.inset.filled", help: "移回螢幕底部置中") {
                actions.recenter()
            }

            divider

            // App
            button("doc.text.magnifyingglass", help: "打開記錄檔") { actions.revealLog() }

            Spacer(minLength: 8)
            Text("\(AppVersion.display) · 按住空白處拖曳可移動")
                .font(.caption2)
                .foregroundStyle(Theme.lavender.opacity(0.55))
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
        .background(Theme.panelGradient.opacity(0.85), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(Theme.lavender.opacity(0.25), lineWidth: 1)
            .allowsHitTesting(false))
    }

    // MARK: - 元件

    private var translationHelp: String {
        guard controller.source.needsTranslation else { return "中文語音不需翻譯" }
        return controller.translationEnabled ? "翻譯成中文：開" : "翻譯成中文：關"
    }

    /// 只有兩種語言，直接做成切換鈕；顯示的是目前在聽的語言。
    private var sourceButton: some View {
        let all = CaptionController.SourceLanguage.allCases
        let current = controller.source
        let next = all[(all.firstIndex(of: current)! + 1) % all.count]
        return button(text: current == .english ? "EN" : "中",
                      help: "目前聽\(current.title)，按一下改聽\(next.title)（字幕紀錄會保留）") {
            Task { await controller.setSource(next) }
        }
    }

    /// 錄音：存成 m4a 加同名的 .srt / .vtt。錄音中變紅並顯示已錄時間，
    /// 一眼看得出還在錄，免得忘了關、錄了一整晚。暫停時變橘色、時間停住。
    private var recordButton: some View {
        let recording = controller.isRecording
        let color: Color = !recording ? .white : (controller.isRecordingPaused ? .orange : .red)
        return button(content: HStack(spacing: 3) {
                          Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                              .font(.system(size: 12, weight: .semibold))
                              .foregroundStyle(color)
                          if let startedAt = controller.recordingStartedAt {
                              TimelineView(.periodic(from: startedAt, by: 1)) { context in
                                  Text(Self.format(controller.recordingElapsed(at: context.date)))
                                      .font(.system(size: 10, weight: .semibold).monospacedDigit())
                              }
                          }
                      },
                      help: recording
                          ? "停止錄音和字幕（錄音與字幕檔存在逐字稿資料夾）"
                          : "開始錄音＋字幕（先為這次錄音命名；存成 m4a 與同名 srt/vtt，切換翻譯不會中斷錄音）",
                      isOn: false, enabled: true) {
            if recording {
                Task { await controller.finishRecording() }
            } else {
                // 命名泡泡從這顆按鈕上方冒出來；按了「開始錄音」才由 AppDelegate 開始錄。
                actions.toggleRecordingPrompt()
            }
        }
        // 回報按鈕位置，命名泡泡的箭頭要對準它。
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            actions.recordButtonFrameChanged(rect)
        }
    }

    private static func format(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.lavender.opacity(0.25))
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
        // 開著用主色紫、hover 用淡紫，跟圖示同色系。
        let fill: Color = isOn ? Theme.violet.opacity(0.85)
            : (isHovered && enabled ? Theme.lavender.opacity(0.2) : .clear)
        return Button(action: action) {
            content
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
                .frame(minWidth: 22, minHeight: 22)
                .padding(.horizontal, 1)
                .background(fill, in: .rect(cornerRadius: 5))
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
            // 超過點擊範圍後交給系統拖曳（performDrag）：自己 setFrameOrigin 的拖法
            // 碰到畫面邊緣不會切換桌面，系統拖曳才會，跟一般 app 拖標題列一樣。
            // 控制面板是字幕的子視窗，要拖父視窗，子視窗會跟著走。
            if let window {
                let target = window.parent ?? window
                self.start = nil
                let before = target.frame.origin
                target.performDrag(with: event)
                AppLog("ui").info("系統拖曳：\(before) → \(target.frame.origin)")
                return
            }
            onDrag?(offset)
        }

        override func mouseUp(with event: NSEvent) {
            // 系統拖曳過後 start 已清掉；這時就算收到 mouseUp 也不算點擊。
            defer { start = nil }
            if !moved && start != nil { onClick?() }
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
            // 用飽和的紫色漸層加白框（紫白主題），深色、淺色畫面上都還找得到。
            .background(Theme.orbGradient, in: .circle)
            .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1.5))
            .shadow(color: Theme.violet.opacity(0.6), radius: 5, y: 1)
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
            .background(Theme.panelGradient.opacity(0.95), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.lavender.opacity(0.35)))
    }
}
