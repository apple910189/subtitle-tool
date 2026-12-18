# AGENTS.md — 給 AI 協作者（Claude Code 等）的專案規則

專案介紹、原理與安裝見 [README.md](README.md)。這份只放「動手改這個 repo 時要遵守的事」。

## Commit 規則

1. **動工前先看 `git status`。** 工作區若已有別人（使用者或其他 session）的改動，先把當下內容單獨 commit，再開始自己的修改。不要把兩者混進同一個 commit。
2. **版本號放在 commit message 第一行，只寫版本、不寫 build 號。** 格式：

   ```
   新增：v0.1.5 可選英文或中文語音，中文語音不翻譯
   ```

   - 類型用中文：`新增：`、`修正：`、`調整：`、`文件：` 等。
   - 版本取自 `Resources/Info.plist` 的 `CFBundleShortVersionString`。
   - 先跑 `tools/build_app.sh` 或 `tools/restart.sh` 讓版本遞增，**再用遞增後的版本**寫 message。
   - 只改文件、沒動 `Sources/`、`Package.swift`、`Resources/AppIcon.icns` 時版本不會遞增，沿用目前版本即可。
3. commit message 內文用中文條列說明改了什麼。
4. **commit 之後一律 push**（`git push origin main`），不用再問使用者。

**為什麼：** 曾經有一次 commit 混進了不是自己寫的改動，而且沒標版本，事後很難對應到 app 裡顯示的版本。

## 建置與測試

| 指令 | 用途 |
|---|---|
| `swift build` | 快速確認能編譯 |
| `./tools/restart.sh` | 重新打包（版本自動遞增）、關掉舊的、開新版 |
| `./tools/build_app.sh` | 只打包成 `dist/LiveCaption.app` |
| `./tools/install.sh` | 打包（版本自動遞增）並裝到 `/Applications`（「登入時自動啟動」需要），不會開 app |
| `./tools/update.sh` | 跑 `install.sh`、確認舊版已結束、清掉 Dock 上指向 `dist/` 等舊路徑的 LiveCaption 圖示，再開 `/Applications` 的新版。**改完程式碼跑這支**（使用者要求建置時順便安裝）。根目錄的 `更新 LiveCaption.command` 是給使用者在 Finder 點兩下用的入口，邏輯只放在 `update.sh` |

- 版本遞增機制：`build_app.sh` 比對 `Sources/`、`Package.swift` 與 `Resources/AppIcon.icns` 的雜湊，有變才把 patch 版本和 build 號加一。圖示算進來是因為換圖示也是看得到的改動。換了圖示 Dock 仍顯示舊的，是 Dock 自己的圖示快取（`DARWIN_USER_CACHE_DIR` 下的 `com.apple.dock.iconcache`），`killall Dock`、升版都刷不掉，`update.sh` 會在圖示變動時刪掉它。版本號只存在 `Resources/Info.plist`。
- 記錄檔：`~/Library/Logs/LiveCaption.log`。視窗位置、穿透狀態等診斷資訊都寫在這裡。
- LiveCaption 是 `.regular` app（出現在 Dock，選單列圖示仍保留當備用出口）。視窗都是 nonactivatingPanel，UI 改動仍以請使用者手動確認為主。

## 設計上的地雷（改 UI 前先讀）

- **四個視窗：** 字幕面板（`CaptionOverlayView`）和控制面板（`ControlPanelView`）各自是一個 `NSPanel`。`ignoresMouseEvents` 是整個視窗一起的，分開才能做到「字幕穿透、控制面板永遠可點」。這兩個視窗的位置只由 `AppDelegate.layout(at:)` 計算。第三個是縮小後的小圖標（`CollapsedIconView`），`collapse()` / `expand()` 切換。控制列右側的隱藏按鈕（👁，取代了原本的 ✕ 關閉）觸發，圖標出現在這顆按鈕的位置；圖標被拖走的話，恢復時讓隱藏按鈕對準圖標，字幕和控制列跟著搬過去。第四個是設定視窗（`SettingsView`，HUD 樣式的 nonactivatingPanel，`becomesKeyOnlyIfNeeded` 不搶鍵盤），控制列齒輪按鈕開關，沒有關閉鈕（HUD 的太小），點設定視窗與控制列以外的地方就關閉（`installSettingsDismiss`，local＋global 滑鼠監聽）；新設定加在這裡，不要再塞回控制列。設定視窗按分類（`SettingsView.Section`）收合，展開狀態存在 `settingsExpandedSections`；內容在 ScrollView 裡，`contentHeightChanged` 回報高度、`applySettingsHeight` 設視窗高度（上限 560 點，標題列不動），所以 host 的 `sizingOptions = []`，不能再用 fittingSize。說明文字一律收進小問號（`helpButton`／`helpText`／`slider(help:)`，點了在下面展開，不用 popover——那是另一個視窗，會被「點外面就關閉」當成外面）；警告、同步狀態這類即時狀態照舊直接顯示。「詳細模式」（`settingsDetailedMode`）展開全部分類並顯示全部說明，不改存起來的收合狀態。
- **兩種視窗模式（控制列的圖釘按鈕「釘選在最上層」，`pinnedOnTop`）：** 開著是懸浮字幕：`nonactivatingPanel`、`.statusBar` 層級。關掉是一般 app 視窗：沒有 `nonactivatingPanel`、`.normal` 層級，點了 app 就變成作用中，前後順序、切換桌面都交給系統。切換時 `applyPinned` → `replace(_:)` 建新視窗、把內容 view 搬過去（建立後改 styleMask 不可靠）；所以任何 `object: panel` 的通知都要改用 `object: nil` 再比對。**不要再自己模擬系統的視窗堆疊**（曾經用 CGWindowList 取樣、暫時升 floating 等，切桌面會閃、被蓋住的字幕會跳上來，最後改成一般視窗才解決）。
- **`nonactivatingPanel`（懸浮字幕模式）：** 點字幕不能搶走影片的焦點，所以 app 不會變成作用中。後果：
  - 系統 tooltip（`.help`）不會出現，提示要自己畫：`TooltipView` 放在 AppDelegate 的獨立提示浮窗（`ignoresMouseEvents`），由 `showTooltip` 擺在游標上方、用計時器跟著滑鼠走。提示浮窗的 sizingOptions 必須留 `.intrinsicContentSize`，否則 fittingSize 是 0x0、提示看不見；hover 只能用 `onHover`，`onContinuousHover` 靠 mouseMoved，非作用中 App 收不到。
  - 例外：字幕面板是 `CaptionPanel`（`canBecomeKey = true`），被點時暫時成為 key window，反白後的 ⌘C／⌘A 才收得到（沒有編輯選單，由 `installCopyShortcut()` 的 local key monitor 轉成 `copy:`；覆寫 `performKeyEquivalent` 實測收不到；按鍵要同時比對 keyCode，注音輸入法下 ⌘C 的字元是「ㄏ」）。游標離開 app 時 `releaseKeyboard()` 讓隱形視窗（`keyboardSink`）接走 key 再收起，字幕面板不再是 key、也不會閃（原本把字幕 orderOut＋orderFront，收起那一下會閃）。**回到影片仍要先點一下影片，空白鍵才會給播放器**——v0.1.51–0.1.56 試過：字幕 orderOut 本身就還不回去、墊截圖視窗、SkyLight 私有函式（`_SLPSSetFrontProcessWithOptions`＋`SLPSPostEventRecordTo`）把焦點交給 Chrome，全都不行，有的還讓點控制列也救不回來；使用者決定接受要點影片。控制面板仍然不能成為 key。
  - 自訂 NSView 要 `acceptsFirstMouse` 回傳 `true`，否則第一下點擊會被吃掉。
- **拖曳：** `isMovableByWindowBackground` 對 `NSHostingView` 無效。拖曳靠 `WindowDragArea`：移動超過點擊範圍後呼叫 `performDrag(with:)` 交給系統拖（子視窗就拖父視窗），碰到畫面邊緣才會切換桌面——自己 setFrameOrigin 做不到；給了 `onClick` 時，沒拖動就放開算點擊（小圖標靠這個同時支援拖與點）。字幕面板的拖曳區要放在捲動內容裡（放在 ScrollView 後面會被 NSScrollView 先接走點擊）；拖在字上是選字。
- **調整大小：** 字幕面板無邊框，上／左／右邊與上角用 `ResizeHandle` 自己追蹤；寬高存在 `captionPanelWidth` / `captionPanelHeight`，控制列寬度跟著字幕面板。
- **視窗大小：** `NSHostingView.sizingOptions = []`，不要讓 SwiftUI 驅動視窗大小。曾經把視窗撐到 2712 點高、跑出螢幕。字幕面板寬度與「看歷史時的高度」由使用者拖邊框決定，平常的高度由泡泡回報（見下面「泡泡」），控制面板的高度由內容回報後再由 AppDelegate 設定（底邊不動、往上長）。
- **字幕歷史：** `CaptionController.lines` 是整個 app 開著期間的歷史（上限 `historyLimit`），停止、切換語言／翻譯都不清空。逐字稿（`records`、`TranscriptWriter`）在開 app 後第一次按開始、或按停止再開始時換新的一份（`newTranscriptPending`，只有控制列的 `toggle()` 會設）；設定變了就插一行「（以下改為…）」說明。**面板與逐字稿的單位不同：** 辨識器一段定稿可以長到三百多字元（講者不停頓就不切），`TranscriptionEngine` 收到定稿時用 `SentenceSplitter` 切成短句（英文 150 字元、中文 45 字上限；切點依序找句末標點 → 子句標點 → 連接詞前 → 空格，都限在中間 60% 範圍內），每句的時間從逐詞的 `audioTimeRange` 算回來，同一結果的句子整批交給主執行緒（分開送會因 Task 不保證順序而顛倒）。逐字稿（`records`）、錄音字幕（`cues`）、翻譯都以短句為單位；字幕面板（`lines`）照使用者要求維持一段一個泡泡，`Line.pieces` 記著它的短句 id，面板譯文是各句譯文依序接起來（同一段只翻一次）。調切句規則用 `LiveCaption --split-test <逐字稿>`。面板自動跟著最新一段，使用者往上捲就停止跟隨，捲回底部恢復。曾做過「切開的句子在面板上一句一句出現」（v0.1.70），使用者改要面板維持原長度，已移除。
- **泡泡（唯一的字幕呈現，設定「泡泡」）：** v0.1.83 起捨棄舊的「整塊底色面板、最新一行加亮條」一般模式，沒有開關（`bubbleMode`、`highlightLatest`、`highlightOpacity`、`latestLineID` 都已移除）。單位是整段（`lines`），**不用切短的句子**——使用者明確要求字幕保留原始內容，細分只給逐字稿（v0.1.76 誤用短句，v0.1.77 改回）。不畫面板底框，每段一個圓角泡泡。最新 `bubbleCount` 段可見，最新一段底色＝`bubbleOpacity`，往前每段減半；更舊的 opacity 0 淡出但留在捲動內容裡，使用者往上捲（`followLatest` 關掉）時全部現身，可看歷史。**跟隨最新時字幕視窗剛好包住最新幾段＋狀態列**（透明視窗比泡泡高的話，點泡泡上方空白會點到 app 而不是影片，使用者回報）：高度用捲動區外的隱藏副本（`bubbleMeasure`，fixedSize）量，狀態列另外量——**不要在 LazyVStack 裡逐列量**：視窗改高度會改變可見的列，v0.1.78 因此陷入「量→改視窗→再量」循環卡死；`AppDelegate.setBubbleLayout` 一律延到下一輪主執行緒才重排，排版途中巢狀呼叫 `layout(at:)` 曾讓字幕在啟動時被搬到左下角。`CaptionPanelActions.bubbleLayoutChanged(高度, 看歷史)` → `AppDelegate.setBubbleLayout`，`layout(at:)` 用 `displayedCaptionHeight`，底邊不動。滾輪往上捲（`followLatest` 關掉）＝看歷史：視窗展開到 `captionHeight`、暫時畫出面板底框（至少 50%）；捲回底部或按「回到最新」就收回。展開時 `onScrollGeometryChange` 補捲動位置讓底邊不動，否則多出的高度會直接碰到底部又被判成回到最新；**不要用 `defaultScrollAnchor(.bottom)`**，看歷史時新字幕進來畫面會跟著漂。拉邊框改的是看歷史時的高度；設定裡的「歷史背景」（`backgroundOpacity`）也只在看歷史時用。
- **辨識中泡泡：** 字幕在跑時，辨識中（volatile）那句固定是最底下的第一個泡泡（最亮），定稿段落從第二個開始減半；`bubbleCount` 只算定稿段落。沒內容時放一個空白撐住一行高、底色調淡，**不要讓它消失**——有內容才出現的話，每句講完它就消失再出現，上面的泡泡一直跳。還沒有字幕時泡泡裡寫「正在聆聽…」，狀態列不再顯示這句。不做版面動畫（LazyVStack 不加整體 `.animation`），只有舊泡泡的淡出用 scoped `.animation { $0.opacity }`；否則定稿那一下整排泡泡會往上滑。
- **使用者捲動的判斷：** `followLatest` 只在「捲動位置往上＋0.5 秒內有滾輪事件」（`ScrollWheelWatcher`，local monitor，啟動時就建）時關掉。不要再用「內容大小沒變、位置往上」推測：新段落進來時視窗改高度、LazyVStack 修正估計列高，系統會調整捲動位置，v0.1.79 常被誤判成往上捲。
- **字幕視窗的穿透要明確設定：** `makeOverlayPanel` 一律 `ignoresMouseEvents = false`。沒設過時系統會讓透明視窗上透明（或很淡）的地方穿透，字幕沒有底框，等於整個字幕穿透、滾輪收不到，要切一次穿透開關才正常（v0.1.79 實測）。
- **回到最新：** 不跟隨最新時（兩種模式都是）捲動區底部出現膠囊按鈕「回到最新」，按了捲到底並恢復跟隨。
- **命名泡泡（`NamePromptView`，`AppDelegate.showNamePrompt(kind)`）：** 錄音命名（`.recording`，指錄音鈕，取消就不錄）和逐字稿命名（`.transcript`，指播放鈕）共用。逐字稿命名：按播放鈕開始字幕時字幕**先開、不等命名**，同時冒出泡泡；按「不命名」、Esc、點外面或 7 秒沒動靜（打字重新倒數、游標停在泡泡上暫停）就用預設檔名；按「命名」由 `nameTranscript` 改名（`TranscriptWriter.rename`，`currentURL` 只在 queue 上動，免得改名和存檔交錯），還沒建檔就先記在 `pendingTranscriptName`，建檔時套用；沒改預填名稱就不改名（預填時間和實際建檔時間差幾秒）。同時只開一個泡泡，`onConfirm`／`onCancel` 只認自己那個視窗（自動取消可能晚到）。**名稱一律經過 `FileNaming.sanitized`**（逐字稿改名、錄音資料夾都是）：拿掉零寬空白等隱形字元，並截到 230 bytes。iCloud 雲碟檔名上限 255 bytes，但本機 APFS 收得下更長的，改名、寫檔當下都不會出錯，要等 iCloud 同步時才被截短改名；app 還記著長名字，之後每存一次就在原路徑生出一份新檔，再被 iCloud 截短加上「 2」「 3」（v0.1.91 一份逐字稿變成 103 份，v0.1.92 修正）。測試：`swiftc Sources/LiveCaption/FileNaming.swift <測試檔>` 單獨編譯就能跑。
- **錄音：** 控制列的錄音鈕先從按鈕上方冒出命名泡泡（`NamePromptView(.recording)`；不用 NSAlert——灰白、跳在螢幕中間、跟介面不搭，使用者要求改掉）。泡泡是每次新建的 `KeyablePanel`（nonactivatingPanel＋可成為 key，打字不用 activate app），掛成字幕的子視窗、層級同字幕；箭頭靠 `recordButtonRect`／`playButtonRect`（按鈕回報的位置）對準按鈕，超出螢幕就把泡泡往內推。輸入框是 NSTextField（要出現時全選預填的 `錄音-時間`、Enter 確定、Esc 取消）；沒有編輯選單，⌘C／V／X／A／Z 由 `installCopyShortcut` 的 local monitor 轉給泡泡。點泡泡以外（錄音命名時錄音鈕除外，它自己切換開關）就取消（`installNamePromptDismiss`）；字幕收起或換視窗時 `detachControlPanel` 一併取消。關閉時懸浮模式下 `surrenderKeyboard()` 把鍵盤還給影片。按「開始錄音」才 `startRecording(named:)`。每次在逐字稿資料夾下建一個以該名稱命名的子資料夾（`/`、`:` 換成 `-`，同名已存在就加「 2」），裡面放 `名稱.m4a`（AAC 48 kHz 立體聲）、同名 `.srt`／`.vtt`（原文＋譯文；**必須跟 m4a 完全同名**，IINA 才會自動載入，v0.1.86 加過「-音頻字幕」已改回）、`逐字稿-名稱.txt`（只含錄音期間句子的逐字稿，由 `cues` 產生，主逐字稿照舊在上層；檔名開頭加「逐字稿-」是使用者要求）。逐字稿資料夾是（`TranscriptWriter.folder`：iCloud 雲碟 `LiveCaption/recording/`，雲碟不存在時退回 `~/Documents/LiveCaption/`；設定裡可自選，存在 `transcriptFolderPath`，每台 Mac 各自、不進 iCloud 同步。選擇視窗開著時 `choosingFolder` 暫停「點外面就關閉設定」），IINA、VLC 會自動載入同名字幕。`AudioRecorder` **自己開一條 SystemAudioCapture，不跟辨識共用**：切換語言／翻譯時辨識會 stop()＋start() 整個重開，共用的話錄音會斷。字幕時間＝辨識這一輪的起點（`SessionClock`，第一塊音訊到達時間）減錄音起點（`originDate`）＋ `speechStart`；兩條串流都用牆上時間對齊，沒聲音時 SCStream 可能不送 buffer，所以錄音落後超過半秒就補靜音。開始錄音時字幕沒開就一起開；按字幕停止會一併停錄音；**按錄音停止（`finishRecording`）也會一併停字幕**（使用者要求，走 `toggle()`，下次開始換新逐字稿）。錄音中控制列多一顆暫停鈕（`toggleRecordingPause`）：`AudioRecorder` 記下暫停時段，暫停中丟掉音訊、不補靜音，`recordingTime(at:)` 把牆上時間換成錄音檔時間時扣掉暫停；字幕照跑，整句落在暫停裡的不進字幕檔，跨邊界的截到邊界。控制列的錄音時間也扣掉暫停（`recordingElapsed`），暫停時錄音鈕變橘色。m4a 要正常 `close()` 才有檔頭，所以結束 app（`applicationShouldTerminate`、`quit()`）都先 `stopRecording()`。
- **翻譯：** `.translationTask` 必須掛在一直存在的 view 上（目前在 `CaptionOverlayView`）。翻譯迴圈就住在那個 closure 裡。
- **共用狀態：** 穿透、透明度（字幕背景、字幕文字、控制面板）、字級、退淡設定都放在 `OverlayState`（AppDelegate 擁有），選單列和控制面板改的是同一份。透明度存在 `UserDefaults`。
- **桌面（Spaces）與層級：** 字幕相關視窗平常都是 `[.managed, .fullScreenAuxiliary]`（`windowBehavior`），只待在一個桌面（使用者不要字幕跟著切換桌面），可在指揮中心或拖到畫面邊緣搬到別的桌面；只有提示浮窗跨所有桌面。釘選時另外要蓋在全螢幕影片上：`spaceDidChange()` 記住主桌面（`homeSpace`）與「從主桌面直接進入的全螢幕」（`companionSpaces`），只有切到這種全螢幕時才 `setJoinAllSpaces(true)` 暫時跨桌面，回主桌面就改回 `.managed`。**不要一直設成跨所有桌面再到別的桌面收起來**：切換動畫中字幕會跟著滑過去、閃一下才消失。原本就開著的全螢幕 app（如全螢幕的 Claude）不顯示。桌面編號與是否全螢幕靠 `Spaces.swift` 的私有 CGS API（公開方法都試過不可靠：看視窗大小在瀏海螢幕上分不出放大與全螢幕；Fullscreen Backdrop 視窗一般桌面也有）。釘選時字幕被搬到另一個一般桌面，那裡就成為主桌面；「搬到目前的桌面」在全螢幕上按是讓字幕跟進這個全螢幕。字幕和控制面板是兩個視窗，控制面板在 `showPanels()` 掛成字幕的子視窗（`addChildWindow`），指揮中心才會當成一個視窗；收起前要 `detachControlPanel()`，`layout(at:)` 必須先搬字幕再搬控制面板。跨桌面拖曳後控制列可能跟歪，`realignControlPanel()` 在字幕移動與換桌面後以字幕位置為準重擺。（曾經在切換桌面時把「落單」的字幕或控制列搬過來，結果每次切換都把字幕拖到新桌面，已移除；兩者靠子視窗關係綁在一起。）「搬到目前的桌面」（選單列、Dock 右鍵、App 選單）用 `bringToActiveSpace`：暫時改成 `.canJoinAllSpaces` 排到前面再改回 `.managed`（orderOut＋orderFront 無效，.managed 視窗會回到原桌面）；縮小／恢復也走這條。設定視窗開著時也掛成字幕的子視窗（`attachSettingsPanel`），才會跟著字幕換桌面；`detachControlPanel()` 會一併拆掉它。層級見上面「兩種視窗模式」。
- **快捷鍵：** 兩個動作（`ShortcutAction`）：隱藏／顯示字幕（預設連按兩下 ⌘）、開關設定（預設 ⌥/；字幕看不到時先把字幕叫到目前桌面再開設定，因為設定視窗掛在字幕底下）。新動作加在 `ShortcutAction`，設定視窗自動多一列。設定視窗「快捷鍵」按「錄製」，收三種形式（`ToggleShortcut.swift`，存 `UserDefaults` 的 `toggleShortcutV2`／`settingsShortcut`；錄到跟另一個動作相同的組合會嗶一聲繼續錄）：修飾鍵＋一般鍵走 Carbon `RegisterEventHotKey`（`GlobalHotKey`，組合被佔用會註冊失敗、設定裡顯示提示）；幾個修飾鍵一起按再放開、同一個修飾鍵連按兩下走 `ModifierGestureDetector`：每 20 毫秒讀 `CGEventSource.flagsState`，並用 `secondsSinceLastEventType` 排除 ⌘C、⌘點擊這類組合。**不要改成 `addGlobalMonitorForEvents(.flagsChanged)` 或 CGEventTap**，那要輔助使用／輸入監控權限；`RegisterEventHotKey` 不能註冊單獨的修飾鍵。輪詢期間要持有 `beginActivity(.userInitiatedAllowingIdleSystemSleep)`：全螢幕影片上或字幕藏起來時 app 沒有看得到的視窗，會被 App Nap 拖慢計時器、完全抓不到連按（v0.1.45 實測）。錄製時設定視窗暫時 `makeKey()` 收按鍵（`installCopyShortcut` 的 local monitor 先交給 `handleRecordingKey`），錄完 `releaseSettingsKeyboard()` 還回鍵盤；設定裡不要用下拉選單，v0.1.46 的下拉選單使用者回報不能用（原因未確認，可能是選單視窗被「點外面就關閉」當成外面）。連按兩下 ⌥ 和 Claude 桌面 app 的預設快捷鍵衝突。隱藏時字幕、控制列、小圖標、設定視窗全收（`hiddenByShortcut`），自動顯示的路徑（`revealOverlay`、`applyPinned`、`spaceDidChange`）都要尊重它；再按一次走 `moveToCurrentSpace`，在全螢幕影片上按就跟進那個全螢幕。選單／Dock 叫字幕會清掉這個狀態。
- **游標退淡：** 設定列的「游標離開時變淡」打開時（`fadeWhenPointerAway`，預設開、存 `UserDefaults`），游標不在字幕面板、控制面板或設定視窗上時，改用設定裡的退淡背景／文字不透明度（預設 0% / 20%，取與一般設定的較小值，`displayed*Opacity`）。偵測靠 `AppDelegate` 每 0.1 秒輪詢 `NSEvent.mouseLocation`，不能用 `onHover`——字幕開了穿透就收不到滑鼠事件。

## 溝通

- 預設一律用繁體中文回覆使用者（包含說明、提問與總結），除非使用者另外指定語言。
- 使用者以繁體中文溝通，程式註解也用繁體中文，而且要寫「為什麼」，不只寫「做什麼」。
