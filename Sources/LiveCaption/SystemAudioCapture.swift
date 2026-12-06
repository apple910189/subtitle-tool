import AVFoundation
import ScreenCaptureKit
import OSLog

/// 用 ScreenCaptureKit 擷取「這台 Mac 正在播放的聲音」。
///
/// 選 ScreenCaptureKit 而不是 BlackHole 之類的虛擬音效驅動，理由有三：
/// 不必安裝 kext/driver、使用者自己仍然聽得到聲音、而且可以用
/// `excludesCurrentProcessAudio` 把自己的聲音排除掉避免回授。
///
/// 代價是即使只要音訊也必須開一條 SCStream，因此仍需要「螢幕錄製」權限。
/// 畫面尺寸壓到 2x2、frame interval 拉到 1 秒，讓視訊那條路幾乎不耗 CPU。
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {

    private let log = AppLog("audio")
    private let outputQueue = DispatchQueue(label: "com.samc.livecaption.audio", qos: .userInitiated)

    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?

    /// 辨識引擎要求的格式（通常是 16 kHz Float32 單聲道）。
    private let targetFormat: AVAudioFormat

    /// 已轉好格式、可以直接餵給辨識器的緩衝區。在 `outputQueue` 上呼叫。
    var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// 串流中途掛掉（例如使用者撤銷權限）時呼叫。
    var onStop: (@Sendable (Error) -> Void)?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
        super.init()
    }

    // MARK: - 生命週期

    func start() async throws {
        // 這一行會觸發「螢幕錄製」權限詢問；沒權限時會丟 SCError。
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        )
        guard let display = content.displays.first else {
            throw CaptureError.noDisplay
        }

        // 抓整個顯示器的音訊混音，但把自己排除掉。
        let filter = SCContentFilter(display: display, excludingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        // 視訊是 SCStream 的必要開銷，壓到最小。
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 6

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
        try await stream.startCapture()
        self.stream = stream
        log.info("系統音訊擷取已啟動")
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        converter = nil
        converterInputFormat = nil
        log.info("系統音訊擷取已停止")
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("串流中止：\(error.localizedDescription)")
        self.stream = nil
        onStop?(error)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard let formatDescription = sampleBuffer.formatDescription,
              let asbd = formatDescription.audioStreamBasicDescription else { return }

        var streamDescription = asbd
        guard let sourceFormat = AVAudioFormat(streamDescription: &streamDescription) else { return }

        // SCK 給的 buffer list 只在 block 內有效，所以轉檔必須在 block 內做完，
        // 傳出去的是我們自己配置的 buffer。
        do {
            try sampleBuffer.withAudioBufferList { audioBufferList, _ in
                guard let input = AVAudioPCMBuffer(
                    pcmFormat: sourceFormat,
                    bufferListNoCopy: audioBufferList.unsafePointer
                ) else { return }

                if let converted = convert(input, from: sourceFormat) {
                    onBuffer?(converted)
                }
            }
        } catch {
            log.error("讀取 audio buffer list 失敗：\(error.localizedDescription)")
        }
    }

    // MARK: - 格式轉換

    /// 48 kHz 立體聲 → 辨識器要的 16 kHz 單聲道。
    private func convert(_ input: AVAudioPCMBuffer, from sourceFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        if sourceFormat == targetFormat { return copy(of: input) }

        // 來源格式理論上固定，但保險起見格式變了就重建 converter。
        if converter == nil || converterInputFormat != sourceFormat {
            converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
            converter?.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
            converterInputFormat = sourceFormat
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return input
        }

        if let conversionError {
            log.error("音訊轉換失敗：\(conversionError.localizedDescription)")
            return nil
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    private func copy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format,
                                          frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for channel in 0..<channels {
                dst[channel].update(from: src[channel], count: Int(buffer.frameLength))
            }
        }
        return copy
    }

    enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? {
            switch self {
            case .noDisplay: "找不到可擷取的顯示器。"
            }
        }
    }
}
