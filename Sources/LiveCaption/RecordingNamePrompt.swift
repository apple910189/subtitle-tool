import AppKit
import SwiftUI

/// 開始錄音前的命名泡泡，從控制列的錄音鈕上方冒出來，箭頭指著錄音鈕。
///
/// 不用 NSAlert：系統對話框是灰白的、跳在螢幕正中間，跟紫色的字幕介面格格不入，
/// 還得讓 app 變成作用中才能打字。這個泡泡住在 nonactivatingPanel 裡，成為 key 就能打字，
/// 影片播放器不會退到後面；關掉後由 AppDelegate 把鍵盤還給影片。
struct RecordingNameView: View {
    /// 箭頭尖端在泡泡裡的 x 位置（對準錄音鈕中心），由 AppDelegate 算好傳進來。
    let arrowX: CGFloat
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @State private var name: String

    static let width: CGFloat = 300
    static let arrowHeight: CGFloat = 7

    init(defaultName: String, arrowX: CGFloat,
         onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.arrowX = arrowX
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _name = State(initialValue: defaultName)
    }

    var body: some View {
        let shape = BubbleShape(arrowX: arrowX, arrowHeight: Self.arrowHeight)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
                Text("為這次錄音命名")
                    .foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))

            RecordingNameField(text: $name, onSubmit: confirm, onCancel: onCancel)
                .frame(height: 20)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.night.opacity(0.7), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.lavender.opacity(0.45), lineWidth: 1))

            Text("錄音、字幕檔和逐字稿會放在逐字稿資料夾下這個名字的資料夾裡。")
                .font(.caption2)
                .foregroundStyle(Theme.lavender.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Spacer()
                pill("取消", primary: false, action: onCancel)
                pill("開始錄音", primary: true, action: confirm)
            }
        }
        .padding(12)
        // 箭頭那一截不放內容。
        .padding(.bottom, Self.arrowHeight)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panelGradient.opacity(0.95), in: shape)
        .overlay(shape.stroke(Theme.lavender.opacity(0.35), lineWidth: 1))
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
private struct RecordingNameField: NSViewRepresentable {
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
        var parent: RecordingNameField
        init(parent: RecordingNameField) { self.parent = parent }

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
