import AppKit
import SwiftUI
import Translation

/// 字幕面板：一塊有底色、可拖曳、可調整大小的面板，裡面是可以用滾輪往回看的字幕歷史。
///
/// 版面由下往上長：新的字幕出現在底部，舊的往上推，眼睛不用追著文字跑。
/// 平常自動跟著最新一句；往上捲去看舊的時就停住不跳，捲回底部才恢復跟隨。
///
/// 視窗大小只由 AppDelegate 決定（使用者拖邊框），SwiftUI 不去驅動它。
/// 中間一度做成「量內容高度再去調整 NSPanel」，結果跟 NSHostingView
/// 自己的 sizing 打架：高度一次算到 2712 點、視窗 y 變成負的跑出螢幕。
///
/// 控制面板在另一個視窗（ControlPanelView），這樣字幕可以讓滑鼠穿透、控制面板照樣能按。
struct CaptionOverlayView: View {

    @Bindable var controller: CaptionController
    /// 透明度、字級存在這裡；設定面板負責改。
    var overlay: OverlayState
    var actions: CaptionPanelActions

    @State private var position = ScrollPosition(edge: .bottom)
    /// 是否跟著最新一句捲動。使用者往上捲就關掉，捲回底部再打開。
    @State private var followLatest = true
    /// 捲動區可見高度。內容不滿一頁時用來把字幕推到底部。
    @State private var viewportHeight: CGFloat = 0
    /// 泡泡模式下最新幾段（含暫定那句）的總高度，跟隨最新時才更新。
    @State private var bubbleRowsHeight: CGFloat = 0
    /// 狀態列（「正在聆聽…」等）的高度，泡泡模式的視窗也要留它的位置。
    @State private var statusHeight: CGFloat = 0

    /// 用來判斷捲動是使用者造成的，還是內容變多造成的。
    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var contentHeight: CGFloat
        var containerHeight: CGFloat
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            history
            statusRow
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    statusHeight = $0
                    reportBubbleLayout()
                }
        }
        // 泡泡模式量「最新幾段」要多高。放在捲動區外、用隱藏的副本量：
        // v0.1.78 在 LazyVStack 裡逐列量，視窗一改高度可見的列就變、量到的總和跟著變，
        // 視窗再改高度……主執行緒卡在這個循環裡（游標轉圈、翻譯也停了）。副本的高度只跟寬度和內容有關。
        .background(alignment: .top) {
            if overlay.bubbleMode { bubbleMeasure }
        }
        // 紫白主題（Theme）：夜空深紫底，邊框一道淡淡的薰衣草光，跟著背景透明度一起變淡。
        // 泡泡模式平常不畫面板底框，往上捲看歷史時才暫時出現（見 panelBackgroundOpacity）。
        .background(Theme.panelGradient.opacity(panelBackgroundOpacity),
                    in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Theme.lavender.opacity(0.35 * panelBackgroundOpacity), lineWidth: 1)
            .allowsHitTesting(false))
        // 面板空白處（捲動區外的邊）也能拖。放在底色之後、內容之下。
        .background { WindowDragArea(onBegin: actions.beginDrag, onDrag: actions.drag) }
        .overlay { resizeHandles }
        .animation(.easeInOut(duration: 0.25), value: overlay.pointerInside)
        // 語言包沒下載時，這個 modifier 會讓系統跳出下載提示。
        // 這個 closure 會一直跑到字幕停止：session 不能帶出去用，
        // 所以翻譯迴圈本身就住在這裡面。這個 view 一直存在，不能搬到會消失的子 view。
        .translationTask(controller.pendingTranslationConfiguration) { session in
            await controller.runTranslation(with: session)
        }
    }

    /// 泡泡模式跟隨最新時不畫底框；往上捲看歷史時暫時畫出來，舊泡泡疊在影片上才讀得清楚。
    /// 這時至少 50%：使用者可能把一般背景調到 0，捲上去卻看不出現在在看歷史。
    private var panelBackgroundOpacity: Double {
        guard overlay.bubbleMode else { return overlay.displayedBackgroundOpacity }
        return followLatest ? 0 : max(overlay.displayedBackgroundOpacity, 0.5)
    }

    // MARK: - 歷史

    private var history: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: rowSpacing) {
                if overlay.bubbleMode {
                    bubbleRows
                    if showsVolatileBubble { volatileBubble }
                } else {
                    lineRows
                    if !controller.volatileText.isEmpty {
                        CaptionRow(original: controller.volatileText, translated: nil,
                                   dimmed: true, background: .none, shadowed: false,
                                   overlay: overlay,
                                   historyText: controller.historyText,
                                   transcriptText: controller.fullTranscriptText)
                    }
                }
            }
            // 每句自己帶 6 點左右內距（放高光底色），外圍內距相應縮小，字的位置跟原本差不多。
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            // 泡泡模式不做整體動畫：辨識中那句定稿時，新段落插進來、辨識中泡泡變空，
            // 整排泡泡會有一段往上滑的動畫（使用者要取消）。泡泡模式只讓淡出本身有動畫，見 bubbleRows。
            .animation(overlay.bubbleMode ? nil : .easeOut(duration: 0.3),
                       value: controller.latestLineID)
            // 內容不滿一頁時貼底，跟原本「新字幕在底部」的習慣一致。
            .frame(maxWidth: .infinity, minHeight: viewportHeight, alignment: .bottomLeading)
            // 捲動區裡的空白處拖曳＝移動視窗；拖在字上則是選字。
            // 必須放在捲動內容裡：放在 ScrollView 後面的話，點擊會被 NSScrollView 先接走。
            .background { WindowDragArea(onBegin: actions.beginDrag, onDrag: actions.drag) }
        }
        .onChange(of: overlay.bubbleMode) { reportBubbleLayout() }
        .onChange(of: followLatest) { reportBubbleLayout() }
        .scrollPosition($position)
        .overlay(alignment: .bottom) {
            if !followLatest {
                jumpToLatestButton
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: followLatest)
        .scrollIndicators(.automatic)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(offset: geometry.contentOffset.y,
                          contentHeight: geometry.contentSize.height,
                          containerHeight: geometry.containerSize.height)
        } action: { old, new in
            viewportHeight = new.containerHeight
            // 看歷史時視窗變高（泡泡模式展開）：捲動位置從頂端算，不補的話多出來的高度
            // 會露出下面的內容、可能直接碰到底部又被判成「回到最新」，視窗馬上縮回去。
            // 補成底邊不動，跟視窗往上長的方向一致。不用 defaultScrollAnchor(.bottom)：
            // 那會讓看歷史時一來新字幕畫面就跟著往上漂。
            let grown = new.containerHeight - old.containerHeight
            if !followLatest && old.contentHeight == new.contentHeight && abs(grown) > 0.5 {
                position.scrollTo(y: max(0, new.offset - grown))
                return
            }
            let atBottom = new.offset + new.containerHeight >= new.contentHeight - 24
            let sameSize = old.contentHeight == new.contentHeight
                && old.containerHeight == new.containerHeight
            if atBottom {
                followLatest = true
            } else if new.offset < old.offset && ScrollWheelWatcher.shared.recentlyScrolled {
                // 只有剛滾過滾輪才算使用者往上捲。原本用「內容大小沒變、位置往上」推測，
                // 但泡泡模式新段落進來時視窗跟著改高度、LazyVStack 也會修正估計的列高，
                // 捲動位置會被系統調整好幾次，常被誤判成往上捲，跳出歷史和「回到最新」（使用者回報）。
                followLatest = false
            }
            if !sameSize && followLatest {
                position.scrollTo(edge: .bottom)
            }
        }
    }

    private let rowSpacing: CGFloat = 4

    /// 一般模式：一段一行，最新一行加左側亮條高光。
    private var lineRows: some View {
        ForEach(controller.lines) { line in
            CaptionRow(original: line.original, translated: line.translated,
                       dimmed: false,
                       background: overlay.highlightLatest && controller.latestLineID == line.id
                           ? .bar(overlay.highlightOpacity) : .none,
                       shadowed: false,
                       overlay: overlay,
                       historyText: controller.historyText,
                       transcriptText: controller.fullTranscriptText)
        }
    }

    /// 泡泡模式：一段一個泡泡。單位跟一般模式一樣是辨識器的整段定稿（`lines`），
    /// 不用切短的句子——使用者要字幕保留原始內容，細分只給逐字稿。
    /// 最新的 `bubbleCount` 段顯示，最新一段最亮、往前每段高光減半；
    /// 更舊的淡出但仍留在捲動內容裡，往上捲（不再跟隨最新）時就全部現身，可以看歷史。
    private var bubbleRows: some View {
        let lines = controller.lines
        let count = max(1, Int(overlay.bubbleCount))
        // 辨識中的泡泡在的時候它是第一個（最亮），定稿的段落從第二個開始減半。
        let shift = showsVolatileBubble ? 1 : 0
        return ForEach(Array(lines.enumerated()), id: \.element.id) { index, bubble in
            let rank = lines.count - 1 - index
            let recent = rank < count
            let age = rank + shift
            CaptionRow(original: bubble.original, translated: bubble.translated,
                       dimmed: false,
                       // 歷史泡泡用固定的淡底色：往上捲時要讀得到，又不能比最新幾段搶眼。
                       background: .bubble(recent
                           ? overlay.bubbleOpacity * pow(0.5, Double(age))
                           : overlay.bubbleOpacity * 0.25),
                       shadowed: true,
                       overlay: overlay,
                       historyText: controller.historyText,
                       transcriptText: controller.fullTranscriptText)
                // 只有這個 opacity 有動畫（舊泡泡淡出），位置不做動畫，泡泡不會往上滑。
                .animation(.easeOut(duration: 0.3)) { $0.opacity(recent || !followLatest ? 1 : 0) }
                // 淡出的泡泡不擋滑鼠：它看不見，選字、右鍵不該點到它。
                .allowsHitTesting(recent || !followLatest)
        }
    }

    /// 泡泡模式下字幕在跑時，辨識中的那句固定佔最底下一個泡泡，沒內容也不消失：
    /// 原本有內容才出現，一句講完消失、下一句開頭又出現，上面的泡泡跟著一直上下跳，很難讀（使用者回報）。
    private var showsVolatileBubble: Bool {
        controller.isRunning || !controller.volatileText.isEmpty
    }

    /// 辨識中那句的文字。空的時候放一個空白撐出一行高；還沒有任何字幕時順便提示正在聽。
    private var volatileBubbleText: String {
        if !controller.volatileText.isEmpty { return controller.volatileText }
        return controller.lines.isEmpty ? "正在聆聽系統音訊…" : " "
    }

    /// 第一個泡泡：辨識中的那句，最亮。沒內容時底色調淡（高度不變），不會留一條空的亮紫色。
    private var volatileBubble: some View {
        CaptionRow(original: volatileBubbleText, translated: nil,
                   dimmed: true,
                   background: .bubble(controller.volatileText.isEmpty
                       ? overlay.bubbleOpacity * 0.25 : overlay.bubbleOpacity),
                   shadowed: true,
                   overlay: overlay,
                   historyText: controller.historyText,
                   transcriptText: controller.fullTranscriptText)
    }

    /// 最新幾段（含暫定那句）的隱藏副本，只拿來量高度。版面跟捲動區裡一樣（同樣的列、列距、內距），
    /// fixedSize 讓它取自己需要的高度，不受視窗高度影響。
    private var bubbleMeasure: some View {
        let recent = Array(controller.lines.suffix(max(1, Int(overlay.bubbleCount))))
        let hasVolatile = showsVolatileBubble
        let volatileText = volatileBubbleText
        return VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(recent) { line in
                CaptionRow(original: line.original, translated: line.translated,
                           dimmed: false, background: .bubble(0), shadowed: true,
                           overlay: overlay, historyText: { "" }, transcriptText: { "" })
            }
            if hasVolatile {
                CaptionRow(original: volatileText, translated: nil,
                           dimmed: true, background: .bubble(0), shadowed: true,
                           overlay: overlay, historyText: { "" }, transcriptText: { "" })
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .allowsHitTesting(false)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            // 沒有任何泡泡時只剩內距，不算，視窗只留狀態列的高度。
            bubbleRowsHeight = recent.isEmpty && !hasVolatile ? 0 : height
            reportBubbleLayout()
        }
    }

    /// 告訴 AppDelegate 泡泡模式要多高的視窗：跟隨最新時剛好包住最新幾段＋狀態列，
    /// 泡泡上方不留透明的視窗，點那裡才會點到後面的影片；看歷史時改用使用者拉的高度。
    private func reportBubbleLayout() {
        guard overlay.bubbleMode else {
            actions.bubbleLayoutChanged(0, false)
            return
        }
        actions.bubbleLayoutChanged(bubbleRowsHeight + statusHeight, !followLatest)
    }

    /// 捲去看歷史時出現的膠囊按鈕：一按回到最新一段（泡泡模式也一樣），恢復跟隨。
    private var jumpToLatestButton: some View {
        Button {
            followLatest = true
            position.scrollTo(edge: .bottom)
        } label: {
            Label("回到最新", systemImage: "arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.violet.opacity(0.9)))
                .overlay(Capsule().strokeBorder(Theme.lavender.opacity(0.6), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 調整大小

    /// 上、左、右三邊和兩個上角可以拖。底邊貼著控制面板，不開放。
    private var resizeHandles: some View {
        // 角落的感應區放大：14 點太小，滑鼠很難剛好停在角上（使用者回報）。
        let edge: CGFloat = 8
        let corner: CGFloat = 26
        return ZStack {
            VStack {
                handle(.top).frame(height: edge).padding(.horizontal, corner)
                Spacer()
            }
            HStack {
                handle(.left).frame(width: edge).padding(.top, corner)
                Spacer()
                handle(.right).frame(width: edge).padding(.top, corner)
            }
            VStack {
                HStack {
                    handle([.top, .left]).frame(width: corner, height: corner)
                    Spacer()
                    ZStack {
                        // 右上角畫一個看得見的握把，游標在 app 上時才出現，提示「這裡可以拉」。
                        // 握把維持原本 14 點大小貼在角上，只有感應區變大。
                        ResizeGrip()
                            .frame(width: 14, height: 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .opacity(overlay.pointerInside ? 0.6 : 0)
                            .allowsHitTesting(false)
                        handle([.top, .right])
                    }
                    .frame(width: corner, height: corner)
                }
                Spacer()
            }
        }
    }

    private func handle(_ edges: ResizeEdges) -> some View {
        ResizeHandle(edges: edges,
                     onBegin: actions.beginResize,
                     onResize: { actions.resize(edges, $0) },
                     onEnd: actions.endResize)
    }

    // MARK: - 狀態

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
            // 泡泡模式的提示寫在辨識中的泡泡裡，這裡不重複，第一句出現時狀態列也不會突然消失。
            if !overlay.bubbleMode && controller.lines.isEmpty && controller.volatileText.isEmpty {
                label("正在聆聽系統音訊…", systemImage: "waveform", tint: Theme.lavender.opacity(0.85))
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
        .opacity(overlay.displayedTextOpacity)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .allowsHitTesting(false)
    }
}

/// 字幕面板上需要 AppKit 才做得到的動作（搬視窗、改視窗大小），由 AppDelegate 提供。
struct CaptionPanelActions {
    var beginDrag: () -> Void
    var drag: (CGSize) -> Void
    var beginResize: () -> Void
    /// 拖哪幾個邊、相對於開始時的螢幕位移。
    var resize: (ResizeEdges, CGSize) -> Void
    var endResize: () -> Void
    /// 泡泡模式的視窗高度：最新幾段＋狀態列的高度（0＝不是泡泡模式），以及是否正在看歷史。
    var bubbleLayoutChanged: (CGFloat, Bool) -> Void
}

/// 一列字幕的底色：一般模式最新一行是左側亮條＋淡紫底，泡泡模式每段都是圓角泡泡。
enum CaptionRowBackground: Equatable {
    case none
    case bar(Double)
    case bubble(Double)
}

/// 一句字幕：上面原文、下面譯文。兩者都要能自由換行。
///
/// 複製的路：反白後 ⌘C 或右鍵「拷貝」、滑鼠移上去時右上角的複製鈕、右鍵選單、控制列的按鈕。
/// ⌘C 靠 CaptionPanel 在被點時暫時成為 key window（不會讓 App 變成作用中）。
private struct CaptionRow: View {
    let original: String
    let translated: String?
    let dimmed: Bool
    /// 一般模式最新一行的亮條，或泡泡模式的泡泡底色（數值是底色不透明度）。
    let background: CaptionRowBackground
    /// 泡泡模式沒有面板底色，字加一點陰影，泡泡變淡時在亮的影片上也讀得到。
    let shadowed: Bool
    var overlay: OverlayState
    let historyText: () -> String
    let transcriptText: () -> String

    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(original)
                .font(.system(size: overlay.fontSize, weight: .medium))
                // 暫定內容用灰字，讓人一眼看出「這句還會改」。
                .foregroundStyle(dimmed ? .white.opacity(0.55) : .white)
                .fixedSize(horizontal: false, vertical: true)

            if let translated {
                Text(translated)
                    .font(.system(size: overlay.fontSize + 3, weight: .semibold))
                    // 譯文用薰衣草紫（原本暖黃），跟紫白主題一致，又跟白色原文分得開。
                    .foregroundStyle(Theme.lavender)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .shadow(color: .black.opacity(shadowed ? 0.7 : 0), radius: 2, y: 1)
        .opacity(overlay.displayedTextOpacity)
        .textSelection(.enabled)
        // 右側留位置給複製鈕，免得長句被它蓋住。
        .padding(.trailing, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 每句都留同樣的內距，只有高光的句子才畫底色：內距跟著高光變的話，
        // 下一批出現時舊句子會整排跳動。
        .padding(.vertical, isBubble ? 6 : 4)
        .padding(.leading, isBubble ? 12 : 8)
        .background {
            switch background {
            case .none:
                EmptyView()
            case .bar(let opacity):
                // 亮度滑桿調底色；左側亮條跟著等比例變，調暗時不會只剩一條刺眼的線。
                HStack(spacing: 0) {
                    Theme.amethyst.opacity(min(1, opacity * 3)).frame(width: 3)
                    Theme.violet.opacity(opacity)
                }
                .clipShape(.rect(cornerRadius: 6))
                // 游標離開、字幕退淡時高光一起變淡，不會留一塊亮紫色在影片上。
                .opacity(overlay.displayedTextOpacity)
                .allowsHitTesting(false)
                .transition(.opacity)
            case .bubble(let opacity):
                // 深紫打底再疊主色紫：只用主色紫的話，減半後在亮的畫面上幾乎看不出泡泡。
                RoundedRectangle(cornerRadius: 10)
                    .fill(Theme.night.opacity(opacity * 0.6))
                    .overlay(RoundedRectangle(cornerRadius: 10).fill(Theme.violet.opacity(opacity)))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Theme.lavender.opacity(opacity * 0.5), lineWidth: 1))
                    .opacity(overlay.displayedTextOpacity)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovered && !dimmed {
                copyButton
            }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            // 這個選單蓋掉了系統對反白文字的右鍵選單，所以把「拷貝」補回來。
            // copy: 送到第一回應者，也就是正在反白的那段文字；沒反白時什麼都不會發生。
            Button("拷貝") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
            Divider()
            Button("複製這句") { copy(combined) }
            Button("複製原文") { copy(original) }
            if let translated {
                Button("複製譯文") { copy(translated) }
            }
            Divider()
            Button("複製全部字幕紀錄") { copy(historyText()) }
            Button("複製逐字稿") { copy(transcriptText()) }
        }
    }

    private var isBubble: Bool {
        if case .bubble = background { true } else { false }
    }

    private var combined: String {
        translated.map { "\(original)\n\($0)" } ?? original
    }

    private var copyButton: some View {
        Button {
            copy(combined)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Theme.violet.opacity(0.6), in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("複製這句")
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 右上角的斜線握把圖樣。
private struct ResizeGrip: View {
    var body: some View {
        Canvas { context, size in
            for inset in [3.0, 7.0] {
                var path = Path()
                path.move(to: CGPoint(x: inset, y: 2))
                path.addLine(to: CGPoint(x: size.width - 2, y: size.height - inset))
                context.stroke(path, with: .color(.white), lineWidth: 1.2)
            }
        }
    }
}

/// 要拖哪幾個邊。
struct ResizeEdges: OptionSet, Sendable {
    let rawValue: Int
    static let left = ResizeEdges(rawValue: 1 << 0)
    static let right = ResizeEdges(rawValue: 1 << 1)
    static let top = ResizeEdges(rawValue: 1 << 2)
}

/// 邊框拖曳區。面板是無邊框的，系統不會幫忙做調整大小，只好自己追蹤滑鼠。
/// 跟 WindowDragArea 一樣用螢幕座標算位移，視窗邊拖邊變也不會讓座標跳動。
struct ResizeHandle: NSViewRepresentable {
    var edges: ResizeEdges
    var onBegin: () -> Void
    var onResize: (CGSize) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.edges = edges
        nsView.onBegin = onBegin
        nsView.onResize = onResize
        nsView.onEnd = onEnd
    }

    final class HandleView: NSView {
        var edges: ResizeEdges = []
        var onBegin: (() -> Void)?
        var onResize: ((CGSize) -> Void)?
        var onEnd: (() -> Void)?
        private var start: NSPoint?

        /// App 永遠不會是作用中的，沒有這個的話第一下點擊會被吃掉。
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private var cursor: NSCursor {
            let position: NSCursor.FrameResizePosition = switch edges {
            case [.top, .left]: .topLeft
            case [.top, .right]: .topRight
            case [.left]: .left
            case [.right]: .right
            default: .top
            }
            return .frameResize(position: position, directions: .all)
        }

        /// 非作用中 App 的 cursor rect 不一定生效，改用 activeAlways 的追蹤區自己換游標。
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds,
                                           options: [.mouseEnteredAndExited, .activeAlways],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { cursor.set() }
        override func mouseExited(with event: NSEvent) {
            if start == nil { NSCursor.arrow.set() }
        }

        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
            onBegin?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let now = NSEvent.mouseLocation
            cursor.set()
            onResize?(CGSize(width: now.x - start.x, height: now.y - start.y))
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            onEnd?()
        }
    }
}

/// 記錄最近一次滾輪事件的時間，用來分辨捲動位置的變化是使用者滾的還是版面變動造成的。
///
/// 用 local monitor：App 不是作用中時，送到自己視窗的滾輪事件照樣會經過 NSApp，
/// local monitor 收得到，不需要輔助使用權限。只記時間、原樣放行事件。
@MainActor
final class ScrollWheelWatcher {
    static let shared = ScrollWheelWatcher()
    private var lastWheel = Date.distantPast
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // 觸控板放開後的慣性捲動也算（momentumPhase），那是使用者那一下的延續。
            if event.scrollingDeltaY != 0 { self?.lastWheel = Date() }
            return event
        }
    }

    /// 0.5 秒內滾過：慣性捲動結束後的最後幾次位置變化也還算在內。
    var recentlyScrolled: Bool { Date().timeIntervalSince(lastWheel) < 0.5 }
}
