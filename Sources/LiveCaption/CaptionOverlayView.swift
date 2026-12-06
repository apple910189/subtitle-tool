import AppKit
import SwiftUI
import Translation

/// 浮在所有視窗之上的字幕條。
///
/// 版面由下往上長：新的字幕出現在底部，舊的往上推，眼睛不用追著文字跑。
///
/// 高度**不固定**，由內容決定，再回報給 NSPanel 去調整視窗大小。
/// 一開始寫成固定高度加 Spacer，結果 SwiftUI 把 Spacer 的擴展優先於
/// Text 的換行，長句子被壓成一行然後截斷成「...」。
struct CaptionOverlayView: View {

    @Bindable var controller: CaptionController
    /// 由視窗層控制「滑鼠穿透」，這裡只負責顯示與切換。
    @Binding var clickThrough: Bool
    /// 內容高度變了就回報，讓 NSPanel 跟著調整。
    var onHeightChange: (CGFloat) -> Void
    var onClose: () -> Void

    @State private var hovering = false
    @State private var showClickThroughHint = false
    @State private var hintTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hovering && !clickThrough {
                controlBar
            }

            // 穿透一開，滑鼠事件全被忽略，控制列再也不會出現。
            // 沒有這則提示的話，使用者等於被鎖在門外而且不知道發生什麼事。
            if clickThrough && showClickThroughHint {
                clickThroughHint
            }

            statusRow

            ForEach(controller.lines) { line in
                captionBubble(original: line.original, translated: line.translated, dimmed: false)
            }

            if !controller.volatileText.isEmpty {
                captionBubble(original: controller.volatileText, translated: nil, dimmed: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 關鍵：垂直方向用理想高度，不讓外層把文字壓扁。
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            onHeightChange(height)
        }
        .animation(.easeOut(duration: 0.15), value: controller.lines.count)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.2), value: showClickThroughHint)
        .onHover { hovering = $0 }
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
        HStack(spacing: 10) {
            button(controller.isRunning ? "stop.fill" : "play.fill",
                   help: controller.isRunning ? "停止" : "開始") {
                Task { await controller.toggle() }
            }
            button("doc.on.doc", help: "複製畫面上的字幕") {
                copyToPasteboard(controller.visibleTranscriptText())
            }
            button("doc.on.clipboard", help: "複製這一輪的全部字幕") {
                copyToPasteboard(controller.fullTranscriptText())
            }
            button("eraser", help: "清除字幕") { controller.clear() }
            button("hand.raised", help: "讓滑鼠穿透字幕（之後要從選單列關閉）") {
                clickThrough = true
            }
            Spacer()
            Text("拖曳可移動")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
            button("xmark", help: "關閉字幕視窗") { onClose() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 9))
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
            label("尚未開始 — 把滑鼠移到這裡按 ▶", systemImage: "waveform",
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

    private func button(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
