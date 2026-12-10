import AVFoundation
import FoundationModels
import Foundation
import Speech
import Translation

/// `LiveCaption --selftest <音檔>`：不碰 ScreenCaptureKit，直接拿音檔驗證
/// 「辨識 → 翻譯」這條路。
///
/// 存在的理由是把故障點拆開：字幕沒出來的時候，這條命令能立刻回答
/// 「是語音模型／翻譯壞了，還是只是螢幕錄製權限沒給」。
enum SelfTest {

    static func run(audioPath: String,
                    sourceIdentifier: String,
                    targetIdentifier: String) async -> Int32 {
        let url = URL(filePath: audioPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("✗ 找不到音檔：\(url.path)")
            return 1
        }

        print("音檔：\(url.lastPathComponent)")
        print("辨識可用：\(SpeechTranscriber.isAvailable)")

        // --- 1. 語言 ---
        let requested = Locale(identifier: sourceIdentifier)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            print("✗ 不支援的辨識語言：\(sourceIdentifier)")
            return 1
        }
        print("辨識語言：\(locale.identifier)")

        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)

        // --- 2. 模型 ---
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                print("下載語音模型中…")
                try await request.downloadAndInstall()
            }
            print("語音模型就緒")
        } catch {
            print("✗ 語音模型安裝失敗：\(error.localizedDescription)")
            return 1
        }

        // --- 3. 辨識 ---
        let collected = Collector()
        let reader = Task {
            do {
                for try await result in transcriber.results where result.isFinal {
                    await collected.append(String(result.text.characters))
                }
            } catch {
                print("辨識串流錯誤：\(error.localizedDescription)")
            }
        }

        do {
            let file = try AVAudioFile(forReading: url)
            // 空檔案會讓 analyzer 永遠等不到結束，必須先擋掉。
            guard file.length > 0 else {
                print("✗ 音檔沒有任何音訊影格")
                reader.cancel()
                return 1
            }
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            print("來源格式：\(file.processingFormat), 長度 \(String(format: "%.1f", seconds)) 秒")
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
        } catch {
            print("✗ 辨識失敗：\(error.localizedDescription)")
            reader.cancel()
            return 1
        }

        _ = await reader.result
        let transcript = await collected.joined()
        guard !transcript.isEmpty else {
            print("✗ 辨識結果是空的")
            return 1
        }
        print("✓ 辨識：\(transcript)")

        // --- 4. 翻譯 ---
        // 來源和目標同一種語言（例如中文語音）就不必翻，app 本身也是這樣處理。
        let sourceCode = Locale.Language(identifier: sourceIdentifier).languageCode
        if sourceCode != nil, sourceCode == Locale.Language(identifier: targetIdentifier).languageCode {
            print("－ 翻譯：來源與目標同語言，略過")
            return 0
        }
        let engine = TranslationEngine(
            source: Locale.Language(identifier: sourceIdentifier),
            target: Locale.Language(identifier: targetIdentifier)
        )
        switch await engine.prepare() {
        case .ready:
            let inbox = Inbox()
            await engine.setDelivery { _, text in
                Task { await inbox.deliver(text) }
            }
            let consumer = Task { await engine.runInstalled() }
            engine.enqueue(id: UUID(), text: transcript)

            let translated = await inbox.wait(seconds: 30)
            await engine.shutdown()
            _ = await consumer.result

            guard let translated else {
                print("✗ 翻譯沒有在 30 秒內回應")
                return 1
            }
            print("✓ 翻譯：\(translated)")
        case .needsDownload:
            print("△ 翻譯：\(sourceIdentifier) → \(targetIdentifier) 語言包尚未下載。")
            print("  開 app 後第一次翻譯時系統會提示下載，或到")
            print("  系統設定 → 一般 → 語言與地區 → 翻譯語言 先下載。")
        case .unsupported:
            print("✗ 翻譯不支援 \(sourceIdentifier) → \(targetIdentifier)")
            return 1
        }

        return 0
    }

    /// 等一則譯文，附逾時。
    private actor Inbox {
        private var value: String?
        private var waiter: CheckedContinuation<String?, Never>?

        func deliver(_ text: String) {
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: text)
            } else {
                value = text
            }
        }

        func wait(seconds: Double) async -> String? {
            if let value { return value }
            // 這個 Task 繼承 Inbox 的 isolation，所以 timedOut() 是同一個
            // actor 上的呼叫，不需要 await。
            let timeout = Task {
                try? await Task.sleep(for: .seconds(seconds))
                self.timedOut()
            }
            let result = await withCheckedContinuation { continuation in
                waiter = continuation
            }
            timeout.cancel()
            return result
        }

        private func timedOut() {
            guard let waiter else { return }
            self.waiter = nil
            waiter.resume(returning: nil)
        }
    }

    private actor Collector {
        private var parts: [String] = []
        func append(_ text: String) { parts.append(text) }
        func joined() -> String {
            parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// `LiveCaption --paragraph-test <逐字稿>`：拿一份逐字稿（舊的帶時間碼格式，
    /// 一行一個片段）跑分段，印出結果。調分段規則或提示詞時不用真的開字幕聽一輪。
    static func paragraphs(transcriptPath: String) async -> Int32 {
        guard let text = try? String(contentsOfFile: transcriptPath, encoding: .utf8) else {
            print("✗ 讀不到逐字稿：\(transcriptPath)")
            return 1
        }
        // 只取「[時:分:秒] 原文」那幾行；譯文行和檔頭跳過。
        // 舊格式沒有停頓資訊，分段只能靠標點和長度。
        let fragments = text.split(separator: "\n").compactMap { line -> Paragrapher.Fragment? in
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
            return Paragrapher.Fragment(text: String(line[line.index(after: close)...]))
        }
        print("片段數：\(fragments.count)")
        print("裝置端模型：\(SystemLanguageModel.default.availability)")
        let breaks = await Paragrapher().breaks(in: fragments)
        let starts = [0] + breaks
        let ends = Array(breaks) + [fragments.count]
        for (start, end) in zip(starts, ends) {
            print("")
            print(TranscriptText.join(fragments[start..<end].map(\.text)))
        }
        return 0
    }
}
