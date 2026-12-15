# 即時字幕 LiveCaption

把 Mac **正在播放的聲音**即時轉成文字（英文或中文），英文可再翻成繁體中文，疊在螢幕上的浮動字幕條裡。
像 Chrome 的即時字幕，但不限瀏覽器 —— YouTube、Zoom、Podcast、任何 app 的聲音都吃。

**全程離線，不花錢，聲音不會離開這台機器。**

---

## 原理

整條路都走 macOS 26 的系統框架，沒有第三方服務，也不用裝虛擬音效驅動：

| 階段 | 用的東西 | 為什麼 |
|---|---|---|
| 擷取系統聲音 | `ScreenCaptureKit` | 不必安裝 BlackHole 之類的驅動，你自己也照常聽得到聲音，還能排除本 app 的聲音避免回授 |
| 語音辨識 | `SpeechAnalyzer` + `SpeechTranscriber` | macOS 26 的新 API，為長時間串流而設計，沒有舊 `SFSpeechRecognizer` 的一分鐘上限 |
| 翻譯 | `Translation` framework | 離線翻譯，`lowLatency` 策略專門給即時場景 |
| 字幕視窗 | `NSPanel` + SwiftUI | 無邊框、背景透明、浮在全螢幕 app 之上，點它不會讓你正在看的影片失焦 |

字幕分兩種顏色，對應辨識器的兩種結果：

- **灰字**：暫定結果（volatile），邊聽邊吐，後面還會被改寫。
- **白字**：定稿結果（final），不會再變。只有這種才送去翻譯 —— 暫定內容每秒變好幾次，翻了只會閃爍。
- **黃字**：譯文。

---

## 需求

- macOS 26 以上（`SpeechAnalyzer` 是 26 才有的）
- Xcode 26 / Swift 6.3 以上

## 安裝

```bash
./tools/install.sh
```

建置並裝到 `/Applications/LiveCaption.app`。之後用 Spotlight（⌘空白）搜尋
「LiveCaption」就能開，不必再跑任何指令。要開機自動啟動的話，
字幕控制面板上的「登入時自動啟動」按鈕。

只想建置不安裝：`./tools/build_app.sh`，產物在 `dist/LiveCaption.app`。

改完程式碼要更新已安裝的版本並打開：在 Finder 點兩下專案根目錄的 `更新 LiveCaption.command`，或在終端機跑 `./tools/update.sh`（打包 → 裝到 `/Applications` → 清掉 Dock 上的舊圖示 → 開新版）。只想試跑、不安裝：`./tools/restart.sh`（重新打包 → 結束執行中的 app → 開 `dist/LiveCaption.app`）。

版本號存在 `Resources/Info.plist`。`build_app.sh` 發現 `Sources/`、`Package.swift` 或 `Resources/AppIcon.icns` 跟上次打包時不同，就自動把 patch 版本與 build 號加一；目前版本顯示在選單列選單最下方，以及字幕控制面板右側。

打包成 `.app` 不是為了好看，有兩個硬性理由：ScreenCaptureKit 需要「螢幕錄製」權限，
而 TCC 是靠 bundle identifier 加簽名記住授權的，裸執行檔沒有穩定身分，
不會出現在系統設定的清單裡；另外「登入時自動啟動」(`SMAppService`) 要求 app
位在 `/Applications`。

## 第一次執行

App 只待在**選單列**（`captions.bubble` 圖示），不佔 Dock，也不會有視窗跳出來。

1. 第一次在字幕條上按 ▶ 開始時，macOS 會要求**螢幕錄製**權限。
   到「系統設定 → 隱私權與安全性 → 螢幕錄製與系統錄音」打開 LiveCaption，然後**重新開啟 app**。
2. 第一次使用某個語言，系統會下載語音模型（幾百 MB，只有一次）。
3. 翻譯語言包若尚未下載，系統會跳出提示；也可以先到
   「系統設定 → 一般 → 語言與地區 → 翻譯語言」預先下載。

## 使用

字幕條底部有一排**常駐的控制面板**（不會自動隱藏），功能都在這裡，滑鼠停在按鈕上會顯示說明。
選單列只留「顯示字幕視窗」「滑鼠穿透字幕」「結束」——也就是面板點不到時的出口。

| 操作 | 位置 |
|---|---|
| 開始／停止 | 控制面板 ▶ ／ ■ |
| 聽的語言 | 控制面板「EN／中」按鈕，按一下切換英文／中文語音。辨識器一次只認一種語言，不會自動偵測。選擇會記住；執行中切換會重啟字幕 |
| 翻譯開關 | 控制面板的對話泡泡圖示（有底色＝開）。關掉只顯示原文，連語言包下載提示都不會跳。執行中切換會重啟字幕。中文語音時反灰 |
| 複製字幕 | 每句右鍵，或控制面板的兩個複製按鈕 |
| 逐字稿 | 控制面板資料夾圖示 → iCloud 雲碟 `LiveCaption/recording/`（沒開 iCloud 雲碟時是 `~/Documents/LiveCaption/`）；可在設定「逐字稿與錄音」改成別的資料夾 |
| 移動字幕 | 直接拖曳字幕條 |
| 滑鼠穿透 | 控制面板手掌圖示。開啟後字幕完全不擋操作、控制面板也會收起，**要從選單列關掉**（選單列圖示會變成禁止手勢提醒你） |
| 重新置中 | 控制面板向下箭頭圖示 |
| 登入時自動啟動／記錄檔 | 控制面板右半段 |
| 關閉視窗／結束 | 控制面板最右邊的 ✕（之後從選單列「顯示字幕視窗」叫回）與電源圖示 |

### 逐字稿

每次開始字幕都會在 iCloud 雲碟的 `LiveCaption/recording/` 建一份（沒開 iCloud 雲碟時改存 `~/Documents/LiveCaption/`；錄音也存在同一個資料夾）

`逐字稿-日期-時間.txt`，記下整場的原文與譯文。不含時間碼，長的段落會切成短句，
一句一段（有譯文時，原文下面緊接譯文）：

```
Now, I've been repeatedly predicting a major banking crisis, particularly in 2028,
現在，我一直在反覆預測一場重大的銀行危機，特別是在2028年，

but I think we, the psychic timing is notoriously difficult, as I've said, um,
但我認為……
```

講者一路講不停時，辨識器的一段會長到好幾百字元。超過長度上限（英文 150 字元、中文 45 字）
就切成短句，切點優先選句號，其次逗號等子句標點，再來是 but／because／但是／所以這類連接詞前面，
都沒有才從最接近中間的空格切。

拿舊的逐字稿檢查切句結果（不用開字幕）：

```bash
dist/LiveCaption.app/Contents/MacOS/LiveCaption --split-test ~/Library/Mobile\ Documents/com~apple~CloudDocs/LiveCaption/recording/逐字稿-….txt
```

畫面上只留最近三行，但檔案留全部。

### 為什麼 ⌘C 沒用

字幕視窗是 `nonactivatingPanel`，不能成為 key window，所以收不到選單的
複製指令。讓它能成為 key window 就會把你正在看的影片焦點搶走 —— 那正是
當初選這種視窗的全部理由。所以複製走右鍵選單和按鈕，不動視窗的焦點行為。

## 排查

字幕控制面板的「**打開記錄檔**」按鈕，或：

```bash
tail -f ~/Library/Logs/LiveCaption.log
```

裡面有啟動、權限、每一句定稿、譯文填入、以及字幕視窗的位置與可見狀態。
刻意只記長度不記內容 —— 不在硬碟上留下聽過的每一句話的逐字稿。

同時也寫 OSLog（`subsystem == "com.samc.livecaption"`），但受限環境下
`log show` 常常讀不到，所以檔案那份才是主力。

## 自測

字幕沒出來時，這條命令能分辨「是模型／翻譯壞了」還是「只是權限沒給」 ——
它完全不碰 ScreenCaptureKit：

```bash
say -o /tmp/t.wav --file-format=WAVE --data-format=LEI16@16000 "Hello, this is a test."
./dist/LiveCaption.app/Contents/MacOS/LiveCaption --selftest /tmp/t.wav en-US zh-Hant
```

中文語音（來源與目標同語言時會略過翻譯）：

```bash
say -v Meijia -o /tmp/zh.wav --file-format=WAVE --data-format=LEI16@16000 "大家好，這是測試。"
./dist/LiveCaption.app/Contents/MacOS/LiveCaption --selftest /tmp/zh.wav zh-TW zh-Hant
```

## 已知限制

- **簽名身分決定 TCC 會不會記住授權**。`build_app.sh` 會自動找 Apple Development
  憑證來簽；找不到才退回 ad-hoc。ad-hoc 簽名每次重建 cdhash 都會變，macOS 當成
  不同程式，螢幕錄製要一直重新授權。
  換過簽名方式或移動過 app 之後，舊記錄要清掉才會重新詢問：

  ```bash
  tccutil reset ScreenCapture com.samc.livecaption
  ```
- **`TranslationSession` 不能存起來事後再用**。`.translationTask` 給的 session
  只在那個 closure 範圍內有效，超出範圍呼叫 `translate` 會在 framework 內部
  assertion failure（SIGTRAP，`try?` 攔不住，整個 app 直接死）。
  所以 `TranslationEngine` 做成工作佇列：session 只待在 `run(with:)` 的區域變數裡。
- **只抓得到主顯示器的混音**，而且是整台機器的聲音，不能只挑某個 app。
- **翻譯只翻定稿句子**，所以譯文會比原文晚個半句到一句出現。這是刻意的取捨。
- 來源語言只有英文（en-US）和中文（zh-TW，輸出繁體）兩種，定義在 `CaptionController.SourceLanguage`；翻譯目標寫死繁體中文。中英夾雜的內容只會照所選語言去認。

## 檔案

```
Sources/LiveCaption/
├── App.swift                 進入點、NSPanel、選單列
├── CaptionController.swift   協調層，UI 唯一的狀態來源
├── SystemAudioCapture.swift  ScreenCaptureKit → 16 kHz 單聲道 PCM
├── TranscriptionEngine.swift SpeechAnalyzer 包裝
├── TranslationEngine.swift   Translation framework 包裝
├── CaptionOverlayView.swift  字幕條 UI
└── SelfTest.swift            --selftest 模式
```
