import SwiftUI

/// 設定面板，住在 AppDelegate 的獨立 HUD 視窗裡。
///
/// 原本是控制列上方展開的一列，選項一多就擠不下，而且會把字幕往上推。
/// 獨立成視窗後要加新設定只要在這裡多一個區塊。
///
/// 視窗是 nonactivatingPanel，系統 tooltip 不會出現，所以說明文字直接寫在畫面上。
struct SettingsView: View {

    @Bindable var overlay: OverlayState
    @Bindable private var sync = SettingsSync.shared
    /// 開關登入時自動啟動，回傳實際結果（可能因為 app 不在 /Applications 而失敗）。
    var setLoginItem: (Bool) -> Bool
    /// 開資料夾選擇視窗，由 AppDelegate 處理（要暫停「點外面就關閉設定」）。
    var chooseTranscriptFolder: () -> Void
    /// 用 @AppStorage 讀，選完資料夾後路徑文字會自己更新。
    @AppStorage(TranscriptWriter.customFolderKey) private var customFolderPath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            section("字幕面板") {
                slider("背景", value: $overlay.backgroundOpacity, range: 0...1)
                // 下限 0.2，避免調到看不見又以為字幕壞了。
                slider("文字", value: $overlay.textOpacity, range: 0.2...1)
                slider("字級", value: $overlay.fontSize, range: 12...36, step: 1) {
                    "\(Int($0)) pt"
                }
            }

            section("新句子") {
                Toggle("最新一句加高光", isOn: $overlay.highlightLatest)
                    .toggleStyle(.checkbox)
                slider("亮度", value: $overlay.highlightOpacity, range: 0.05...0.6)
                    .disabled(!overlay.highlightLatest)
                    .opacity(overlay.highlightLatest ? 1 : 0.4)
            }

            section("泡泡") {
                Toggle("泡泡模式：一段一個泡泡，不顯示面板底框", isOn: $overlay.bubbleMode)
                    .toggleStyle(.checkbox)
                // 用滑桿不用下拉選單或 Stepper：設定視窗不搶鍵盤，下拉選單曾經不能用（見 AGENTS.md）。
                Group {
                    slider("顯示段數", value: $overlay.bubbleCount, range: 1...5, step: 1) {
                        "\(Int($0)) 段"
                    }
                    slider("亮度", value: $overlay.bubbleOpacity, range: 0.1...1)
                }
                .disabled(!overlay.bubbleMode)
                .opacity(overlay.bubbleMode ? 1 : 0.4)
                note("最新一段最亮，往前每段高光減半，超過段數的淡出；往上捲仍可看歷史。字幕保留辨識的原始段落，切短的句子只用在逐字稿。")
            }

            section("控制列") {
                // 下限 0.3：再低就找不到按鈕在哪了。
                slider("不透明度", value: $overlay.controlOpacity, range: 0.3...1)
            }

            section("游標離開時") {
                Toggle("游標離開時變淡", isOn: $overlay.fadeWhenPointerAway)
                    .toggleStyle(.checkbox)
                Group {
                    slider("背景", value: $overlay.fadedBackgroundOpacity, range: 0...1)
                    slider("文字", value: $overlay.fadedTextOpacity, range: 0.05...1)
                }
                .disabled(!overlay.fadeWhenPointerAway)
                .opacity(overlay.fadeWhenPointerAway ? 1 : 0.4)
                note("看影片時游標不在字幕上，就換成這組比較淡的設定；不會比上面的一般設定更深。")
            }

            section("快捷鍵") {
                ForEach(ShortcutAction.allCases, id: \.self) { shortcutRow($0) }
                if overlay.toggleShortcut.kind == .doubleTap
                    && overlay.toggleShortcut.flags == .maskAlternate {
                    // 使用者實測：Claude 桌面 app 預設也用連按兩下 ⌥，兩邊會一起觸發。
                    note("注意：Claude 等 app 也用連按兩下 ⌥ 當快捷鍵，會一起觸發。")
                }
                note("可錄三種：修飾鍵＋按鍵（如 ⌃H）、幾個修飾鍵一起按再放開（如 ⌃⌥）、同一個修飾鍵連按兩下（如 ⌘⌘）。esc 取消。在任何 app（包括全螢幕影片）都有效；隱藏時連小圖標都不留。")
            }

            section("一般") {
                // 「釘選在最上層」移到控制列的圖釘按鈕，常切換的開關不要藏在設定裡。
                Toggle("登入時自動啟動", isOn: Binding(
                    get: { overlay.loginItemEnabled },
                    set: { overlay.loginItemEnabled = setLoginItem($0) }
                ))
                .toggleStyle(.checkbox)
                note("需要把 app 裝在「應用程式」資料夾（tools/install.sh）。")
            }

            section("逐字稿與錄音") {
                HStack(spacing: 8) {
                    Text(Self.displayPath(TranscriptWriter.folder, custom: !customFolderPath.isEmpty))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("選擇…") { chooseTranscriptFolder() }
                        .controlSize(.small)
                    Button("預設") { customFolderPath = "" }
                        .controlSize(.small)
                        .disabled(customFolderPath.isEmpty)
                }
                note("預設存在 iCloud 雲碟的 LiveCaption/recording。改了從下一份逐字稿或錄音開始生效；這個路徑不會同步到其他 Mac。")
            }

            section("同步") {
                Toggle("用 iCloud 在多台 Mac 間同步設定", isOn: $sync.enabled)
                    .toggleStyle(.checkbox)
                // 固定佔兩行：設定視窗的高度只在打開時量一次，狀態文字變長也不會被截掉。
                note(sync.status).lineLimit(2, reservesSpace: true)
                note("同一個 Apple ID 的 Mac 共用外觀、字級、快捷鍵、字幕大小與語音語言；視窗位置各台分開。")
            }

            HStack {
                Button("重設外觀") { overlay.resetAppearance() }
                Spacer()
                Text("即時字幕 \(AppVersion.display)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        // 滑桿、按鈕等系統控制項的強調色跟著紫白主題。
        .tint(Theme.violet)
        .padding(16)
        .frame(width: 360)
        // HUD 視窗本身是灰黑毛玻璃，疊一層半透明夜空紫，跟字幕、控制列同一個調子。
        .background(Theme.panelGradient.opacity(0.7))
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 一個動作的快捷鍵：目前的組合、錄製、清除。
    @ViewBuilder
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let recording = overlay.recordingShortcut == action
        let shortcut = overlay.shortcut(for: action)
        HStack(spacing: 8) {
            Text(action.title)
                .frame(width: 70, alignment: .leading)
            Text(recording ? "請按下快捷鍵…" : shortcut.label)
                .foregroundStyle(recording ? .secondary : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(minWidth: 120, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(recording ? Theme.lavender : .secondary.opacity(0.5)))
            Spacer()
            Button(recording ? "取消" : "錄製") {
                overlay.recordingShortcut = recording ? nil : action
            }
            .controlSize(.small)
            Button("清除") { overlay.setShortcut(.off, for: action) }
                .controlSize(.small)
                .disabled(shortcut.kind == .off || recording)
        }
        if overlay.failedShortcuts.contains(action) && overlay.recordingShortcut == nil {
            note("「\(action.title)」這組快捷鍵已被其他 app 或系統佔用，請換一組。")
                .foregroundStyle(.red)
        }
    }

    /// 路徑寫短一點才放得下：iCloud 雲碟的長路徑改成「iCloud 雲碟/…」，家目錄改成 ~。
    private static func displayPath(_ url: URL, custom: Bool) -> String {
        var path = url.path
        let cloud = SettingsSync.cloudRoot.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(cloud) {
            path = "iCloud 雲碟" + path.dropFirst(cloud.count)
        } else if path.hasPrefix(home) {
            path = "~" + path.dropFirst(home.count)
        }
        return custom ? path : path + "（預設）"
    }

    private func section(_ title: String,
                         @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.lavender)
            content()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double? = nil,
                        format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))%" })
        -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(width: 60, alignment: .leading)
            if let step {
                Slider(value: value, in: range, step: step).controlSize(.small)
            } else {
                Slider(value: value, in: range).controlSize(.small)
            }
            Text(format(value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}
