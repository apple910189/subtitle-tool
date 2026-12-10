import AppKit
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
/// 控制面板在另一個視窗（ControlPanelView），這樣字幕可以讓滑鼠穿透、控制面板照樣能按。
struct CaptionOverlayView: View {

    @Bindable var controller: CaptionController
    /// 透明度存在這裡；控制面板負責改。
    var overlay: OverlayState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(controller.lines) { line in
                captionBubble(original: line.original, translated: line.translated, dimmed: false)
            }

            if !controller.volatileText.isEmpty {
                captionBubble(original: controller.volatileText, translated: nil, dimmed: true)
            }

            // 狀態列固定在最底部，緊貼下方的控制面板。
            statusRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 2)
        // 回報內容高度，AppDelegate 判斷游標是否碰到字幕時只算有內容的部分。
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            overlay.captionContentHeight = height
        }
        // 沒有 Spacer：VStack 取自然高度，外層 frame 把它推到底部。
        // 當初那個 Spacer 的擴展優先於 Text 換行，才害長句被截斷。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(.easeOut(duration: 0.15), value: controller.lines.count)
        .animation(.easeInOut(duration: 0.25), value: overlay.pointerInside)
        // 語言包沒下載時，這個 modifier 會讓系統跳出下載提示。
        // 這個 closure 會一直跑到字幕停止：session 不能帶出去用，
        // 所以翻譯迴圈本身就住在這裡面。
        .translationTask(controller.pendingTranslationConfiguration) { session in
            await controller.runTranslation(with: session)
        }
    }

    // MARK: - 元件

    @ViewBuilder
    private var statusRow: some View {
        switch controller.state {
        case .preparing(let message):
            label(message, systemImage: "hourglass", tint: .white.opacity(0.85))
        case .failed(let message):
            label(message, systemImage: "exclamationmark.triangle.fill", tint: .orange)
        case .idle:
            label("尚未開始 — 按下方控制列的 ▶", systemImage: "waveform",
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
        .opacity(overlay.displayedTextOpacity)
        .textSelection(.enabled)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(overlay.displayedBackgroundOpacity), in: .rect(cornerRadius: 11))
        // ⌘C 在這裡行不通：nonactivatingPanel 不能成為 key window，
        // 所以收不到選單的複製指令——而讓它能成為 key window 就會把
        // 正在看的影片焦點搶走，那正是這個 panel 要避免的事。
        // 改用右鍵選單和控制列按鈕（滑鼠穿透開著時只剩控制列）。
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
}
