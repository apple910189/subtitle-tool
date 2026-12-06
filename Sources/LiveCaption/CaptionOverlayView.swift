import SwiftUI
import Translation

/// 浮在所有視窗之上的字幕條。
///
/// 版面刻意由下往上長：新的字幕出現在底部，舊的往上推，
/// 這樣眼睛不用追著文字跑，和串流平台的字幕行為一致。
struct CaptionOverlayView: View {

    @Bindable var controller: CaptionController
    /// 由視窗層控制「滑鼠穿透」，這裡只負責顯示與切換。
    @Binding var clickThrough: Bool
    var onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)

            if hovering && !clickThrough {
                controlBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            statusRow

            ForEach(controller.lines) { line in
                captionBubble(original: line.original, translated: line.translated, dimmed: false)
            }

            if !controller.volatileText.isEmpty {
                captionBubble(original: controller.volatileText, translated: nil, dimmed: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(16)
        .animation(.easeOut(duration: 0.15), value: controller.lines.count)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        // 語言包沒下載時，這個 modifier 會讓系統跳出下載提示；
        // 拿到 session 後交給 controller，之後就能離線翻譯。
        // 這個 closure 會一直跑到字幕停止。session 不能帶出去用，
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
            button("eraser", help: "清除字幕") { controller.clear() }
            button(clickThrough ? "hand.raised.slash" : "hand.raised",
                   help: clickThrough ? "目前滑鼠會穿透字幕" : "讓滑鼠穿透字幕") {
                clickThrough.toggle()
            }
            Spacer()
            Text("拖曳可移動")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
            button("xmark", help: "關閉") { onClose() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 9))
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

    /// 一句字幕：上面原文、下面譯文。
    private func captionBubble(original: String, translated: String?, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(original)
                .font(.system(size: 17, weight: .medium))
                // 暫定內容用灰字，讓人一眼看出「這句還會改」。
                .foregroundStyle(dimmed ? .white.opacity(0.55) : .white)

            if let translated {
                Text(translated)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.42))
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.78), in: .rect(cornerRadius: 11))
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
