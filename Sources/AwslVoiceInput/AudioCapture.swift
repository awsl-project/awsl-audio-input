@preconcurrency import AVFoundation
import Accelerate
import Foundation

final class AudioCapture: @unchecked Sendable {
    typealias SamplesHandler = @MainActor (Data, Float) -> Void

    private let engine = AVAudioEngine()
    private let conversionQueue = DispatchQueue(label: "local.awsl.AwslVoiceInput.audio-conversion")
    private let targetSampleRate: Double = 16_000
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var isRunning = false
    private var handler: SamplesHandler?

    func start(handler: @escaping SamplesHandler) throws {
        if isRunning { return }
        self.handler = handler

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "AwslVoiceInput", code: -10, userInfo: [NSLocalizedDescriptionKey: "未检测到可用麦克风"])
        }

        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(domain: "AwslVoiceInput", code: -11, userInfo: [NSLocalizedDescriptionKey: "无法构造目标音频格式"])
        }

        targetFormat = target
        guard let converter = AVAudioConverter(from: inputFormat, to: target) else {
            throw NSError(domain: "AwslVoiceInput", code: -12, userInfo: [NSLocalizedDescriptionKey: "无法初始化麦克风音频转换"])
        }
        self.converter = converter

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.conversionQueue.async {
                self.process(buffer: buffer)
            }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        if !isRunning { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        handler = nil
        isRunning = false
    }

    private func process(buffer: AVAudioPCMBuffer) {
        guard let converter, let targetFormat else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        let inputProvider = SingleBufferInputProvider(buffer: buffer)
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error, withInputFrom: inputProvider.provideInput)

        if status == .error || outBuffer.frameLength == 0 { return }

        guard let channel = outBuffer.floatChannelData?[0] else { return }
        let frames = Int(outBuffer.frameLength)

        var rms: Float = 0
        vDSP_rmsqv(channel, 1, &rms, vDSP_Length(frames))

        let byteCount = frames * MemoryLayout<Float>.size
        let data = Data(bytes: channel, count: byteCount)

        if let handler {
            Task { @MainActor [data, rms] in
                handler(data, rms)
            }
        }
    }
}

private final class SingleBufferInputProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private let lock = NSLock()
    private var consumed = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func provideInput(
        _ packetCount: AVAudioPacketCount,
        _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>
    ) -> AVAudioBuffer? {
        lock.lock()
        defer { lock.unlock() }

        if consumed {
            status.pointee = .noDataNow
            return nil
        }

        consumed = true
        status.pointee = .haveData
        return buffer
    }
}
