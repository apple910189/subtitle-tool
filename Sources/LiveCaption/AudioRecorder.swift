import AVFoundation
import Foundation

/// 把系統音訊錄成 m4a（AAC），搭配「名稱-音頻字幕.srt／.vtt」就能邊聽邊看字幕。
///
/// 自己開一條 SystemAudioCapture，不跟辨識共用：切換語言或翻譯時辨識流程會整個
/// 停掉再開（辨識器建立時就綁定語言），共用的話錄音會跟著斷掉一截。
/// 分開之後錄音從按下到停止都不中斷，字幕只是那幾秒少幾個字。
final class AudioRecorder: @unchecked Sendable {

    private let log = AppLog("recorder")
    /// 寫檔都在這條 queue 上，file、framesWritten、origin 只在這裡動。
    private let queue = DispatchQueue(label: "com.samc.livecaption.recorder")
    private let capture: SystemAudioCapture
    private let format: AVAudioFormat
    private var file: AVAudioFile?
    private var framesWritten: AVAudioFramePosition = 0
    private var origin: Date?
    private var silenceFilled: TimeInterval = 0
    /// 暫停的時段（牆上時間）。最後一段 end 是 nil 表示正在暫停。
    /// 錄音檔裡沒有這些時段，換算字幕時間要扣掉，補靜音也不能把它們補回來。
    private var pauses: [(start: Date, end: Date?)] = []

    let audioURL: URL

    /// 擷取中途掛掉時呼叫（例如權限被撤銷）。
    var onStop: (@Sendable (Error) -> Void)?

    init(url: URL) throws {
        // 存原始的 48 kHz 立體聲：給人聽的，不需要降成辨識用的 16 kHz 單聲道。
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw RecorderError.format
        }
        self.format = format
        audioURL = url
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            // 96 kbps：講話、影片聲音都夠清楚，一小時約 43 MB。
            AVEncoderBitRateKey: 96_000,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings,
                               commonFormat: .pcmFormatFloat32, interleaved: false)
        capture = SystemAudioCapture(targetFormat: format)
    }

    func start() async throws {
        capture.onBuffer = { [weak self] buffer in
            self?.queue.async { self?.write(buffer) }
        }
        capture.onStop = { [weak self] error in self?.onStop?(error) }
        try await capture.start()
        log.info("開始錄音：\(audioURL.lastPathComponent)")
    }

    /// 停止並關檔。AAC 的 m4a 要正常關檔才寫得出檔頭，沒關的檔案播放器打不開。
    func stop() async {
        await capture.stop()
        queue.sync {
            file?.close()
            file = nil
            let seconds = Double(framesWritten) / format.sampleRate
            log.info("錄音結束：\(String(format: "%.1f", seconds)) 秒，補靜音 \(String(format: "%.1f", silenceFilled)) 秒")
        }
    }

    /// 暫停：之後的音訊直接丟掉，不寫檔也不補靜音，錄音檔裡就是接續的。
    func pause() {
        queue.sync {
            guard !paused else { return }
            pauses.append((start: Date(), end: nil))
            log.info("錄音暫停")
        }
    }

    func resume() {
        queue.sync {
            guard paused, let last = pauses.indices.last else { return }
            pauses[last].end = Date()
            log.info("錄音繼續")
        }
    }

    /// 某個牆上時刻對應到錄音檔裡的第幾秒。暫停期間的時刻都對到暫停開始那一秒
    /// （錄音檔裡那段不存在）。第一塊音訊到之前沒有起點，回傳 nil。
    func recordingTime(at date: Date) -> TimeInterval? {
        queue.sync { origin.map { elapsed(at: date, origin: $0) } }
    }

    private var paused: Bool { pauses.last.map { $0.end == nil } ?? false }

    /// 從起點到 date 的時間，扣掉中間暫停的部分。只在 queue 上呼叫。
    private func elapsed(at date: Date, origin: Date) -> TimeInterval {
        var seconds = date.timeIntervalSince(origin)
        for pause in pauses {
            let start = max(pause.start, origin)
            let end = min(pause.end ?? date, date)
            if end > start { seconds -= end.timeIntervalSince(start) }
        }
        return seconds
    }

    // MARK: - 寫檔

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let file, !paused else { return }
        let now = Date()
        let rate = format.sampleRate
        if origin == nil {
            // buffer 到的時候它的聲音已經播完了，所以起點往前推一個 buffer 的長度。
            origin = now.addingTimeInterval(-Double(buffer.frameLength) / rate)
        }
        // 沒有聲音時 SCStream 可能不送 buffer。不補的話錄音會比實際時間短，
        // 後面的字幕全部對不上，所以落後超過半秒就補一段靜音，讓錄音跟著牆上時間走。
        if let origin {
            let expected = elapsed(at: now, origin: origin) * rate
            let gap = expected - Double(framesWritten) - Double(buffer.frameLength)
            if gap > rate / 2 {
                writeSilence(frames: AVAudioFramePosition(gap), to: file)
            }
        }
        do {
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
        } catch {
            log.error("寫入錄音失敗：\(error.localizedDescription)")
        }
    }

    private func writeSilence(frames: AVAudioFramePosition, to file: AVAudioFile) {
        var remaining = frames
        let chunk = AVAudioFrameCount(format.sampleRate)
        while remaining > 0 {
            let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(chunk)))
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channels = silence.floatChannelData else { return }
            silence.frameLength = count
            for channel in 0..<Int(format.channelCount) {
                channels[channel].update(repeating: 0, count: Int(count))
            }
            do {
                try file.write(from: silence)
            } catch {
                log.error("補靜音失敗：\(error.localizedDescription)")
                return
            }
            framesWritten += AVAudioFramePosition(count)
            remaining -= AVAudioFramePosition(count)
        }
        silenceFilled += Double(frames) / format.sampleRate
    }

    enum RecorderError: LocalizedError {
        case format
        var errorDescription: String? { "無法建立錄音格式。" }
    }
}

/// 一句字幕在錄音裡的時間，加上原文與譯文。
struct SubtitleCue: Sendable {
    let id: UUID
    var start: TimeInterval
    var end: TimeInterval
    let original: String
    var translated: String?
}

/// 把字幕寫成「名稱-音頻字幕.srt／.vtt」，再加一份「名稱-逐字稿.txt」，只含這段錄音期間的句子。
/// 檔名加上用途是使用者要求：資料夾裡一眼分得出哪個是字幕、哪個是逐字稿。
/// 檔名仍以錄音名稱開頭，VLC、IINA 的模糊比對（檔名含影片名稱）還是會自動載入字幕。
///
/// 錄音的 .txt 跟主逐字稿分開：主逐字稿從按開始算起、跨越多次錄音，
/// 放進錄音資料夾的要剛好對得上這段錄音，所以從 cues 另外產生。
/// 同 TranscriptWriter，整份重寫：譯文比原文晚到，重寫最簡單也不會亂序。
final class SubtitleWriter: @unchecked Sendable {

    private let log = AppLog("subtitle")
    private let queue = DispatchQueue(label: "com.samc.livecaption.subtitle")
    let srtURL: URL
    let vttURL: URL
    let txtURL: URL
    private let txtHeader: String

    init(audioURL: URL, startedAt: Date) {
        let folder = audioURL.deletingLastPathComponent()
        let name = audioURL.deletingPathExtension().lastPathComponent
        srtURL = folder.appending(path: "\(name)-音頻字幕.srt")
        vttURL = folder.appending(path: "\(name)-音頻字幕.vtt")
        txtURL = folder.appending(path: "\(name)-逐字稿.txt")
        let readable = DateFormatter()
        readable.dateFormat = "yyyy-MM-dd HH:mm:ss"
        txtHeader = "# 錄音逐字稿\n# 開始時間：\(readable.string(from: startedAt))\n\n\n"
    }

    func save(_ cues: [SubtitleCue]) {
        let timed = Self.normalized(cues)
        let transcript = txtHeader + TranscriptWriter.render(timed.map {
            TranscriptWriter.Paragraph(original: $0.original, translated: $0.translated)
        })
        queue.async { [srtURL, vttURL, txtURL, log] in
            do {
                try Self.srt(timed).write(to: srtURL, atomically: true, encoding: .utf8)
                try Self.vtt(timed).write(to: vttURL, atomically: true, encoding: .utf8)
                try transcript.write(to: txtURL, atomically: true, encoding: .utf8)
            } catch {
                log.error("字幕檔寫入失敗：\(error.localizedDescription)")
            }
        }
    }

    /// 每句至少顯示一秒，但不蓋到下一句：重疊的字幕在播放器裡會疊成兩層，很難讀。
    static func normalized(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        let sorted = cues.sorted { $0.start < $1.start }
        return sorted.indices.map { index in
            var cue = sorted[index]
            cue.end = max(cue.end, cue.start + 1)
            if index + 1 < sorted.count {
                let next = sorted[index + 1].start
                cue.end = max(cue.start + 0.1, min(cue.end, next))
            }
            return cue
        }
    }

    private static func text(_ cue: SubtitleCue) -> String {
        if let translated = cue.translated, !translated.isEmpty {
            return "\(cue.original)\n\(translated)"
        }
        return cue.original
    }

    static func srt(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { index, cue in
            "\(index + 1)\n\(stamp(cue.start, separator: ",")) --> \(stamp(cue.end, separator: ","))\n\(text(cue))\n"
        }
        .joined(separator: "\n")
    }

    static func vtt(_ cues: [SubtitleCue]) -> String {
        "WEBVTT\n\n" + cues.map { cue in
            "\(stamp(cue.start, separator: ".")) --> \(stamp(cue.end, separator: "."))\n\(text(cue))\n"
        }
        .joined(separator: "\n")
    }

    /// SRT 用逗號、VTT 用句點分隔毫秒，其他一樣。
    static func stamp(_ seconds: TimeInterval, separator: String) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d",
                      ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }
}

/// 一輪辨識流程的音訊起點。辨識結果的時間是從這輪第一塊音訊算起，
/// 要加上它和錄音起點的差，才是在錄音裡的時間。每次（含切換語言、翻譯的內部重開）都換一個。
final class SessionClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _origin: Date?

    var origin: Date? {
        lock.withLock { _origin }
    }

    /// 擷取端每塊音訊都呼叫，只記第一塊。
    func mark(bufferDuration: TimeInterval) {
        lock.withLock {
            if _origin == nil { _origin = Date().addingTimeInterval(-bufferDuration) }
        }
    }
}
