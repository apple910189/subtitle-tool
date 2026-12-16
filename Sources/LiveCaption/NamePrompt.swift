import AppKit
import SwiftUI

/// 命名泡泡：從控制列按鈕上方冒出來，箭頭指著那顆按鈕。錄音前（錄音鈕）和開始字幕時
/// （播放鈕，替逐字稿命名）共用，差別由 `Kind` 決定。
///
/// 不用 NSAlert：系統對話框是灰白的、跳在螢幕正中間，跟紫色的字幕介面格格不入，
/// 還得讓 app 變成作用中才能打字。這個泡泡住在 nonactivatingPanel 裡，成為 key 就能打字，
/// 影片播放器不會退到後面；關掉後由 AppDelegate 把鍵盤還給影片。
struct NamePromptView: View {

    enum Kind {
        /// 錄音前命名，取消就不錄。
        case recording
        /// 開始字幕時替逐字稿命名。字幕已經在跑，取消只是不命名（用預設檔名）；
        /// 一段時間沒動靜也自動取消，免得泡泡一直擋在字幕上、搶著鍵盤。
        case transcript

        var icon: String { self == .recording ? "record.circle" : "doc.text" }
        var iconColor: Color { self == .recording ? .red : Theme.lavender }
        var title: String { self == .recording ? "為這次錄音命名" : "為這份逐字稿命名" }
        var hint: String {
            self == .recording
                ? "錄音、字幕檔和逐字稿會放在逐字稿資料夾下這個名字的資料夾裡。"
                : "字幕已經開始。逐字稿會存成這個名字；取消就用預設名稱。"
        }
        var confirmTitle: String { self == .recording ? "開始錄音" : "命名" }
        var cancelTitle: String { self == .recording ? "取消" : "不命名" }
        /// 幾秒沒動靜自動取消；nil 表示不會。
        var autoCancelSeconds: Int? { self == .recording ? nil : 7 }
    }

    let kind: Kind
    /// 箭頭尖端在泡泡裡的 x 位置（對準按鈕中心），由 AppDelegate 算好傳進來。
    let arrowX: CGFloat
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @State private var name: String
    /// 自動取消的倒數。打字就重新計算，游標停在泡泡上時暫停：這些都表示使用者正在處理它。
    @State private var remaining: Int
    @State private var hovering = false

    static let width: CGFloat = 300
    static let arrowHeight: CGFloat = 7

    init(kind: Kind, defaultName: String, arrowX: CGFloat,
         onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.kind = kind
        self.arrowX = arrowX
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _name = State(initialValue: defaultName)
        _remaining = State(initialValue: kind.autoCancelSeconds ?? 0)
    }

    var body: some View {
        let shape = BubbleShape(arrowX: arrowX, arrowHeight: Self.arrowHeight)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Image(systemName: kind.icon)
                    .foregroundStyle(kind.iconColor)
                Text(kind.title)
                    .foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))

            NameField(text: $name, onSubmit: confirm, onCancel: onCancel)
                .frame(height: 20)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.night.opacity(0.7), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.lavender.opacity(0.45), lineWidth: 1))

            Text(kind.hint)
                .font(.caption2)
                .foregroundStyle(Theme.lavender.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                if kind.autoCancelSeconds != nil {
                    // 倒數直接顯示，使用者才知道泡泡為什麼會自己消失。
                    Text(hovering ? "倒數暫停" : "\(remaining) 秒後自動略過")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.lavender.opacity(0.55))
                }
                Spacer()
                pill(kind.cancelTitle, primary: false, action: onCancel)
                pill(kind.confirmTitle, primary: true, action: confirm)
            }
        }
        .padding(12)
        // 箭頭那一截不放內容。
        .padding(.bottom, Self.arrowHeight)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panelGradient.opacity(0.95), in: shape)
        .overlay(shape.stroke(Theme.lavender.opacity(0.35), lineWidth: 1))
        .onHover { hovering = $0 }
        .onChange(of: name) { _, _ in
            if let seconds = kind.autoCancelSeconds { remaining = seconds }
        }
        .task {
            guard kind.autoCancelSeconds != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if hovering { continue }
                remaining -= 1
                if remaining <= 0 {
                    onCancel()
                    return
                }
            }
        }
    }

    private func confirm() { onConfirm(name) }

    /// 跟控制列按鈕同一套：主要動作用主色紫，次要的只有淡紫外框。
    private func pill(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(primary ? Theme.violet : Color.clear, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.lavender.opacity(primary ? 0 : 0.4), lineWidth: 1))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// 圓角框底下接一個往下的箭頭。畫成一個形狀，外框才能連續描到箭頭上，
/// 分開畫的話箭頭和框之間會多一條線。
private struct BubbleShape: Shape {
    var arrowX: CGFloat
    var arrowHeight: CGFloat
    var radius: CGFloat = 9
    var arrowHalfWidth: CGFloat = 7

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - arrowHeight)
        // 箭頭不能伸進圓角裡。
        let tip = min(max(arrowX, body.minX + radius + arrowHalfWidth),
                      body.maxX - radius - arrowHalfWidth)
        var path = Path()
        path.move(to: CGPoint(x: body.minX + radius, y: body.minY))
        path.addLine(to: CGPoint(x: body.maxX - radius, y: body.minY))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY),
                    tangent2End: CGPoint(x: body.maxX, y: body.minY + radius), radius: radius)
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - radius))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY),
                    tangent2End: CGPoint(x: body.maxX - radius, y: body.maxY), radius: radius)
        path.addLine(to: CGPoint(x: tip + arrowHalfWidth, y: body.maxY))
        path.addLine(to: CGPoint(x: tip, y: rect.maxY))
        path.addLine(to: CGPoint(x: tip - arrowHalfWidth, y: body.maxY))
        path.addLine(to: CGPoint(x: body.minX + radius, y: body.maxY))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY),
                    tangent2End: CGPoint(x: body.minX, y: body.maxY - radius), radius: radius)
        path.addLine(to: CGPoint(x: body.minX, y: body.minY + radius))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY),
                    tangent2End: CGPoint(x: body.minX + radius, y: body.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// 名稱輸入框。用 NSTextField 而不是 SwiftUI TextField：要在出現時就全選預設名稱
/// （直接打字就取代、按 Enter 就用預設），還要攔 Esc 取消，SwiftUI 的 TextField 都做不到。
private struct NameField: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.font = .systemFont(ofSize: 13)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NameField
        init(parent: NameField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.text = control.stringValue
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}

/// 一放進視窗就取得焦點並全選。等下一輪主執行緒：此時視窗才剛排到前面、成為 key。
private final class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.currentEditor()?.selectAll(nil)
            // 深色底上預設的黑色游標看不見。
            (self.currentEditor() as? NSTextView)?.insertionPointColor = .white
        }
    }
}
