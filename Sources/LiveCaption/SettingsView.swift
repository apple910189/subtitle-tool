import SwiftUI

/// 設定面板，住在 AppDelegate 的獨立 HUD 視窗裡。
///
/// 原本是控制列上方展開的一列，選項一多就擠不下，而且會把字幕往上推。
/// 獨立成視窗後要加新設定只要在這裡多一個區塊。
///
/// 設定變多以後整頁太長（使用者回報），所以：
/// - 每個分類可以點標題收合，展開狀態記在 UserDefaults，下次打開維持原樣。
/// - 內容放在 ScrollView 裡，視窗高度跟著內容走但有上限，超過就用滾輪捲。
/// - 說明文字收進每個分類／項目旁的小問號，點了才在下面展開。
///   不用 popover：popover 是另一個視窗，點它會被「點外面就關閉設定」當成外面，
///   而且視窗是 nonactivatingPanel，系統 tooltip 也不會出現。
/// - 「詳細模式」一次展開全部分類、顯示全部說明，給第一次設定或想看清楚的人。
struct SettingsView: View {

    @Bindable var overlay: OverlayState
    @Bindable private var sync = SettingsSync.shared
    /// 開關登入時自動啟動，回傳實際結果（可能因為 app 不在 /Applications 而失敗）。
    var setLoginItem: (Bool) -> Bool
    /// 開資料夾選擇視窗，由 AppDelegate 處理（要暫停「點外面就關閉設定」）。
    var chooseTranscriptFolder: () -> Void
    /// 內容的完整高度（固定頂列＋捲動內容），AppDelegate 據此調整視窗高度（有上限）。
    var contentHeightChanged: (CGFloat) -> Void = { _ in }
    /// 用 @AppStorage 讀，選完資料夾後路徑文字會自己更新。
    @AppStorage(TranscriptWriter.customFolderKey) private var customFolderPath = ""
    /// 展開中的分類，用換行分隔存成字串（@AppStorage 不收 Set）。
    /// 預設只展開最常調的「字幕面板」，其他收起來，避免一打開就是一長串。
    @AppStorage("settingsExpandedSections") private var expandedRaw = Section.caption.rawValue
    @AppStorage("settingsDetailedMode") private var detailed = false
    /// 點了小問號、目前展開說明的項目。不存：說明看過就好，下次打開不必還開著。
    @State private var shownHelp: Set<String> = []
    @State private var headerHeight: CGFloat = 0
    @State private var bodyHeight: CGFloat = 0

    /// 分類的 rawValue 就是標題，也是存在 UserDefaults 裡的鍵，改名會讓使用者的展開狀態失效（無害）。
    enum Section: String, CaseIterable {
        case caption = "字幕面板"
        case bubble = "泡泡"
        case control = "控制列"
        case fade = "游標離開時"
        case shortcut = "快捷鍵"
        case general = "一般"
        case transcript = "逐字稿與錄音"
        case sync = "同步"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    headerHeight = $0
                    contentHeightChanged(headerHeight + bodyHeight)
                }
            Divider().opacity(0.4)
            ScrollView(.vertical) {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        bodyHeight = $0
                        contentHeightChanged(headerHeight + bodyHeight)
                    }
            }
            .scrollIndicators(.automatic)
        }
        .font(.system(size: 12))
        // 滑桿、按鈕等系統控制項的強調色跟著紫白主題。
        .tint(Theme.violet)
        .frame(width: 360)
        .frame(maxHeight: .infinity, alignment: .top)
        // HUD 視窗本身是灰黑毛玻璃，疊一層半透明夜空紫，跟字幕、控制列同一個調子。
        .background(Theme.panelGradient.opacity(0.7))
    }

    /// 固定在頂端、不跟著捲：詳細模式開關和全部展開／收合。
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Toggle("詳細模式", isOn: $detailed)
                    .toggleStyle(.checkbox)
                helpButton("detailed")
                Spacer()
                if !detailed {
                    let allOpen = expanded.count == Section.allCases.count
                    Button(allOpen ? "全部收合" : "全部展開") {
                        expanded = allOpen ? [] : Set(Section.allCases)
                    }
                    .controlSize(.small)
                }
            }
            if shownHelp.contains("detailed") {
                note("展開全部分類並顯示每個項目的說明。關掉後回到原本的收合狀態，說明改成點小問號才看。")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(.caption, help: "平常字幕沒有面板底框，只有泡泡；往上捲看歷史時才畫出底框。") {
                // 平常沒有面板底框，這個背景只在往上捲看歷史時出現（至少 50%）。
                slider("歷史背景", value: $overlay.backgroundOpacity, range: 0...1,
                       help: "往上捲看歷史時面板底框的不透明度，最少會用 50%，免得歷史字幕疊在影片上看不清楚。")
                // 下限 0.2，避免調到看不見又以為字幕壞了。
                slider("文字", value: $overlay.textOpacity, range: 0.2...1,
                       help: "字幕文字的不透明度。最低 20%，避免調到看不見。")
                slider("字級", value: $overlay.fontSize, range: 12...36, step: 1,
                       help: "字幕原文的字級，譯文跟著等比例調整。") { "\(Int($0)) pt" }
            }

            section(.bubble, help: "一段一個泡泡。辨識中那句在最底下、最亮，往前每段高光減半，超過段數的淡出；在字幕上往上捲可看歷史。字幕保留辨識的原始段落，切短的句子只用在逐字稿。") {
                // 用滑桿不用下拉選單或 Stepper：設定視窗不搶鍵盤，下拉選單曾經不能用（見 AGENTS.md）。
                slider("顯示段數", value: $overlay.bubbleCount, range: 1...5, step: 1,
                       help: "除了辨識中那句以外，同時看得到幾段已定稿的字幕。") { "\(Int($0)) 段" }
                slider("亮度", value: $overlay.bubbleOpacity, range: 0.1...1,
                       help: "最新一個泡泡的底色不透明度，往前每段減半。")
            }

            section(.control, help: nil) {
                // 下限 0.3：再低就找不到按鈕在哪了。
                slider("不透明度", value: $overlay.controlOpacity, range: 0.3...1,
                       help: "字幕下方控制列的不透明度。最低 30%，免得找不到按鈕。")
            }

            section(.fade, help: "看影片時游標不在字幕上，就換成這組比較淡的設定；不會比上面的一般設定更深。") {
                Toggle("游標離開時變淡", isOn: $overlay.fadeWhenPointerAway)
                    .toggleStyle(.checkbox)
                Group {
                    slider("背景", value: $overlay.fadedBackgroundOpacity, range: 0...1)
                    slider("文字", value: $overlay.fadedTextOpacity, range: 0.05...1)
                }
                .disabled(!overlay.fadeWhenPointerAway)
                .opacity(overlay.fadeWhenPointerAway ? 1 : 0.4)
            }

            section(.shortcut, help: "可錄三種：修飾鍵＋按鍵（如 ⌃H）、幾個修飾鍵一起按再放開（如 ⌃⌥）、同一個修飾鍵連按兩下（如 ⌘⌘）。esc 取消。在任何 app（包括全螢幕影片）都有效；隱藏時連小圖標都不留。") {
                ForEach(ShortcutAction.allCases, id: \.self) { shortcutRow($0) }
                if overlay.toggleShortcut.kind == .doubleTap
                    && overlay.toggleShortcut.flags == .maskAlternate {
                    // 使用者實測：Claude 桌面 app 預設也用連按兩下 ⌥，兩邊會一起觸發。
                    // 這是警告不是說明，不收進問號。
                    note("注意：Claude 等 app 也用連按兩下 ⌥ 當快捷鍵，會一起觸發。")
                }
            }

            section(.general, help: nil) {
                // 「釘選在最上層」移到控制列的圖釘按鈕，常切換的開關不要藏在設定裡。
                HStack(spacing: 4) {
                    Toggle("登入時自動啟動", isOn: Binding(
                        get: { overlay.loginItemEnabled },
                        set: { overlay.loginItemEnabled = setLoginItem($0) }
                    ))
                    .toggleStyle(.checkbox)
                    helpButton("login")
                }
                helpText("login", "需要把 app 裝在「應用程式」資料夾（tools/install.sh）。")
            }

            section(.transcript, help: "預設存在 iCloud 雲碟的 LiveCaption/recording。改了從下一份逐字稿或錄音開始生效；這個路徑不會同步到其他 Mac。") {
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
            }

            section(.sync, help: "同一個 Apple ID 的 Mac 共用外觀、字級、快捷鍵、字幕大小與語音語言；視窗位置各台分開。") {
                Toggle("用 iCloud 在多台 Mac 間同步設定", isOn: $sync.enabled)
                    .toggleStyle(.checkbox)
                // 同步狀態是即時狀態不是說明，照舊直接顯示。
                note(sync.status).lineLimit(2)
            }

            HStack {
                Button("重設外觀") { overlay.resetAppearance() }
                Spacer()
                Text("即時字幕 \(AppVersion.display)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 分類與說明

    private var expanded: Set<Section> {
        get { Set(expandedRaw.split(separator: "\n").compactMap { Section(rawValue: String($0)) }) }
        nonmutating set {
            expandedRaw = Section.allCases.filter(newValue.contains).map(\.rawValue).joined(separator: "\n")
        }
    }

    /// 詳細模式下全部視為展開，但不改存起來的狀態，關掉詳細模式就回到原樣。
    private func isExpanded(_ section: Section) -> Bool {
        detailed || expanded.contains(section)
    }

    private func isHelpShown(_ id: String) -> Bool {
        detailed || shownHelp.contains(id)
    }

    private func section(_ section: Section, help: String?,
                         @ViewBuilder content: () -> some View) -> some View {
        let open = isExpanded(section)
        let helpID = "section." + section.rawValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                // 整列標題都可點，不只箭頭；詳細模式下全部展開，不能個別收合。
                Button {
                    var set = expanded
                    if set.contains(section) { set.remove(section) } else { set.insert(section) }
                    expanded = set
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .opacity(detailed ? 0.3 : 1)
                        Text(section.rawValue)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.lavender)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(detailed)
                if open, help != nil { helpButton(helpID) }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            if open {
                if let help { helpText(helpID, help) }
                content()
                    .padding(.leading, 15)
            }
        }
        .padding(.vertical, 2)
    }

    /// 小問號：點一下在下面展開說明，再點收起。詳細模式下說明全開，問號就不必出現。
    @ViewBuilder
    private func helpButton(_ id: String) -> some View {
        if !detailed || id == "detailed" {
            Button {
                if shownHelp.contains(id) { shownHelp.remove(id) } else { shownHelp.insert(id) }
            } label: {
                Image(systemName: shownHelp.contains(id) ? "questionmark.circle.fill" : "questionmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func helpText(_ id: String, _ text: String) -> some View {
        if isHelpShown(id) {
            note(text)
                .padding(.leading, 15)
        }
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

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double? = nil, help: String? = nil,
                        format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))%" })
        -> some View {
        let helpID = "slider." + title + (help ?? "")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    Text(title)
                    if help != nil { helpButton(helpID) }
                }
                .frame(width: 76, alignment: .leading)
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
            if let help, isHelpShown(helpID) {
                note(help)
            }
        }
    }
}
