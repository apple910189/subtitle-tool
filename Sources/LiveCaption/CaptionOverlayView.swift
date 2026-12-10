import AppKit
import ServiceManagement
import SwiftUI
import Translation

/// 浮在所有視窗之上的字幕條。
///
/// 版面由下往上長：新的字幕出現在底部，舊的往上推，眼睛不用追著文字跑。
///
/// 防截斷的責任放在每個 Text 自己的 fixedSize 上，不是靠改視窗大小。
/// 中間一度做成「量內容高度再去調整 NSPanel」，結果跟 NSHostingView
/// 自己的 sizing 打架：高度一次算到 2712 點、視窗 y 變成負的跑出螢幕，
/// hover 顯示控制列還會觸發「改高度 → 滑鼠脫離 → 收起控制列 → 再改回去」
/// 的震盪。視窗維持固定高度就沒有這些問題。
///
/// 控制面板常駐在底部、不會自動隱藏，原本選單列上的功能也都搬到這裡。
struct CaptionOverlayView: View {

    @Bindable var controller: CaptionController
    /// 由視窗層控制「滑鼠穿透」，這裡只負責顯示與切換。
    @Binding var clickThrough: Bool
    var actions: PanelActions

    @State private var loginItemEnabled = SMAppService.mainApp.status == .enabled
    @State private var showClickThroughHint = false
    @State private var hintTask: Task<Void, Never>?
    /// 滑鼠正停在哪個控制列按鈕上（用 help 文字當識別）。
    @State private var hoveredHelp: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(controller.lines) { line in
                captionBubble(original: line.original, translated: line.translated, dimmed: false)
            }

            if !controller.volatileText.isEmpty {
                captionBubble(original: controller.volatileText, translated: nil, dimmed: true)
            }

            // 狀態列與控制列固定在最底部：字幕往上長，控制項不會跟著被推走。
            // 內容超出視窗高度時是頂端被裁掉，底部的控制項永遠看得到。
            statusRow

            // 穿透一開，滑鼠事件全被忽略，控制列再也不會出現。
            // 沒有這則提示的話，使用者等於被鎖在門外而且不知道發生什麼事。
            if clickThrough && showClickThroughHint {
                clickThroughHint
            }

            // 穿透時面板收不到點擊，按鈕留著只會讓人以為壞了。
            if !clickThrough {
                controlBar
            }
        }
        .padding(16)
        // 沒有 Spacer：VStack 取自然高度，外層 frame 把它推到底部。
        // 當初那個 Spacer 的擴展優先於 Text 換行，才害長句被截斷。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(.easeOut(duration: 0.15), value: controller.lines.count)
        .animation(.easeOut(duration: 0.15), value: clickThrough)
        .animation(.easeOut(duration: 0.1), value: hoveredHelp)
        .animation(.easeOut(duration: 0.2), value: showClickThroughHint)
        .onHover { inside in
            if !inside { hoveredHelp = nil }
        }
        .onChange(of: clickThrough) { _, isOn in
            hintTask?.cancel()
            guard isOn else {
                showClickThroughHint = false
                return
            }
            showClickThroughHint = true
            hintTask = Task {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                showClickThroughHint = false
            }
        }
        // 語言包沒下載時，這個 modifier 會讓系統跳出下載提示。
        // 這個 closure 會一直跑到字幕停止：session 不能帶出去用，
        // 所以翻譯迴圈本身就住在這裡面。
        .translationTask(controller.pendingTranslationConfiguration) { session in
            await controller.runTranslation(with: session)
        }
    }

    // MARK: - 元件

    private var controlBar: some View {
        HStack(spacing: 6) {
            // 字幕
            button(controller.isRunning ? "stop.fill" : "play.fill",
                   help: controller.isRunning ? "停止字幕" : "開始字幕", tipAlignment: .topLeading) {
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
            button("hand.raised", help: "讓滑鼠穿透字幕（之後要從選單列關閉）") {
                clickThrough = true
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
            Text("\(AppVersion.display) · 拖曳可移動")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
            button("xmark", help: "關閉字幕視窗（從選單列可再打開）") { actions.close() }
            button("power", help: "結束即時字幕", tipAlignment: .topTrailing) { actions.quit() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 9))
        // 可能在別處（例如系統設定）被改掉，每次出現都重讀一次。
        .onAppear { loginItemEnabled = SMAppService.mainApp.status == .enabled }
    }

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

    private var clickThroughHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.slash.fill")
            Text("滑鼠穿透已開啟，字幕不再接受點擊。要關閉請點選單列的字幕圖示。")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.black)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 1.0, green: 0.78, blue: 0.3), in: .rect(cornerRadius: 9))
    }

    @ViewBuilder
    private var statusRow: some View {
        switch controller.state {
        case .preparing(let message):
            label(message, systemImage: "hourglass", tint: .white.opacity(0.85))
        case .failed(let message):
            label(message, systemImage: "exclamationmark.triangle.fill", tint: .orange)
        case .idle:
            label("尚未開始 — 按下方的 ▶", systemImage: "waveform",
                  tint: .white.opacity(0.7))
        case .running:
            if controller.lines.isEmpty && controller.volatileText.isEmpty {
                label("正在聆聽系統音訊…", systemImage: "waveform", tint: .white.opacity(0.7))
            }
        }
    }

    private func label(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.7), in: .rect(cornerRadius: 9))
    }

    /// 一句字幕：上面原文、下面譯文。兩者都要能自由換行。
    private func captionBubble(original: String, translated: String?, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(original)
                .font(.system(size: 17, weight: .medium))
                // 暫定內容用灰字，讓人一眼看出「這句還會改」。
                .foregroundStyle(dimmed ? .white.opacity(0.55) : .white)
                .fixedSize(horizontal: false, vertical: true)

            if let translated {
                Text(translated)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.42))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.78), in: .rect(cornerRadius: 11))
        // ⌘C 在這裡行不通：nonactivatingPanel 不能成為 key window，
        // 所以收不到選單的複製指令——而讓它能成為 key window 就會把
        // 正在看的影片焦點搶走，那正是這個 panel 要避免的事。
        // 改用右鍵選單和控制列按鈕。
        .contextMenu {
            Button("複製原文") { copyToPasteboard(original) }
            if let translated {
                Button("複製譯文") { copyToPasteboard(translated) }
                Button("複製原文與譯文") { copyToPasteboard("\(original)\n\(translated)") }
            }
            Divider()
            Button("複製畫面上的字幕") { copyToPasteboard(controller.visibleTranscriptText()) }
            Button("複製這一輪的全部字幕") { copyToPasteboard(controller.fullTranscriptText()) }
        }
    }

    private func copyToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 控制列按鈕。
    ///
    /// 提示框是自己畫的，不靠 `.help`：系統 tooltip 只在 App 是作用中時才會出現，
    /// 而 nonactivatingPanel 正是讓 LiveCaption 永遠不會變成作用中 App 的設計，
    /// 所以 `.help` 在這裡等於沒有。保留它只是給 VoiceOver 用。
    private func button(_ systemImage: String, help: String,
                        tipAlignment: Alignment = .top,
                        isOn: Bool = false, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        button(content: Image(systemName: systemImage)
                   .font(.system(size: 12, weight: .semibold)),
               help: help, tipAlignment: tipAlignment, isOn: isOn, enabled: enabled, action: action)
    }

    private func button(text: String, help: String,
                        tipAlignment: Alignment = .top,
                        action: @escaping () -> Void) -> some View {
        button(content: Text(text).font(.system(size: 11, weight: .bold)),
               help: help, tipAlignment: tipAlignment, isOn: false, enabled: true, action: action)
    }

    /// isOn：開關型按鈕開著時加底色。enabled 為 false 時反灰但仍顯示提示，
    /// 讓人知道為什麼不能按。
    private func button(content: some View, help: String,
                        tipAlignment: Alignment, isOn: Bool, enabled: Bool,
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
        .onHover { inside in
            if inside {
                hoveredHelp = help
            } else if hoveredHelp == help {
                hoveredHelp = nil
            }
        }
        // overlay 不參與排版，提示框出現時字幕和控制列都不會跳動。
        .overlay(alignment: tipAlignment) {
            if isHovered {
                Text(help)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.9), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.2)))
                    .offset(y: -34)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .zIndex(isHovered ? 1 : 0)
    }
}
