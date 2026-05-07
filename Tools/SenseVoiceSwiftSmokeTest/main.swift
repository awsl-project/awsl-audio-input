import AVFoundation
import CSherpaOnnx
import Foundation

private struct Arguments {
    let modelDir: String
    let wavPath: String?
}

private enum SmokeTestError: LocalizedError {
    case missingModel(String)
    case missingTokens(String)
    case recognizerCreateFailed
    case streamCreateFailed
    case resultCreateFailed
    case invalidArguments

    var errorDescription: String? {
        switch self {
        case .missingModel(let path): return "找不到 SenseVoice 模型: \(path)"
        case .missingTokens(let path): return "找不到 tokens.txt: \(path)"
        case .recognizerCreateFailed: return "SherpaOnnxCreateOfflineRecognizer 失败"
        case .streamCreateFailed: return "SherpaOnnxCreateOfflineStream 失败"
        case .resultCreateFailed: return "SherpaOnnxGetOfflineStreamResult 失败"
        case .invalidArguments: return "用法: SenseVoiceSwiftSmokeTest [--model-dir models/sense-voice] [--wav path/to/audio.wav]"
        }
    }
}

@main
struct SenseVoiceSwiftSmokeTest {
    static func main() throws {
        let arguments = try parseArguments()
        let modelDir = URL(fileURLWithPath: arguments.modelDir)
        let modelPath = preferredModelPath(in: modelDir)
        let tokensPath = modelDir.appendingPathComponent("tokens.txt").path

        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw SmokeTestError.missingModel(modelPath)
        }
        guard FileManager.default.fileExists(atPath: tokensPath) else {
            throw SmokeTestError.missingTokens(tokensPath)
        }

        if let wavPath = arguments.wavPath {
            let samples = try readMonoFloatSamples(from: wavPath)
            let text = try decode(samples: samples, modelPath: modelPath, tokensPath: tokensPath)
            print(text)
            return
        }

        print("Swift sherpa-onnx smoke test OK")
        print("model: \(modelPath)")
        print("tokens: \(tokensPath)")
    }

    private static func parseArguments() throws -> Arguments {
        var modelDir = "models/sense-voice"
        var wavPath: String?
        var index = 1
        let args = CommandLine.arguments

        while index < args.count {
            let arg = args[index]
            if arg == "--model-dir" {
                guard index + 1 < args.count else { throw SmokeTestError.invalidArguments }
                modelDir = args[index + 1]
                index += 2
                continue
            }
            if arg == "--wav" {
                guard index + 1 < args.count else { throw SmokeTestError.invalidArguments }
                wavPath = args[index + 1]
                index += 2
                continue
            }
            throw SmokeTestError.invalidArguments
        }

        return Arguments(modelDir: modelDir, wavPath: wavPath)
    }

    private static func preferredModelPath(in modelDir: URL) -> String {
        let int8 = modelDir.appendingPathComponent("model.int8.onnx").path
        if FileManager.default.fileExists(atPath: int8) { return int8 }
        return modelDir.appendingPathComponent("model.onnx").path
    }

    private static func decode(samples: [Float], modelPath: String, tokensPath: String) throws -> String {
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = 16_000
        config.feat_config.feature_dim = 80
        config.model_config.sense_voice.model = cString(modelPath)
        config.model_config.sense_voice.language = cString("auto")
        config.model_config.sense_voice.use_itn = 1
        config.model_config.tokens = cString(tokensPath)
        config.model_config.provider = cString("cpu")
        config.model_config.num_threads = 4
        config.decoding_method = cString("greedy_search")
        config.max_active_paths = 4

        guard let recognizer = SherpaOnnxCreateOfflineRecognizer(&config) else {
            throw SmokeTestError.recognizerCreateFailed
        }
        defer { SherpaOnnxDestroyOfflineRecognizer(recognizer) }

        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else {
            throw SmokeTestError.streamCreateFailed
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }

        samples.withUnsafeBufferPointer { buffer in
            SherpaOnnxAcceptWaveformOffline(stream, 16_000, buffer.baseAddress, Int32(buffer.count))
        }
        SherpaOnnxDecodeOfflineStream(recognizer, stream)

        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw SmokeTestError.resultCreateFailed
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }

        guard let text = result.pointee.text else { return "" }
        return String(cString: text)
    }

    private static func cString(_ value: String) -> UnsafePointer<CChar>? {
        (value as NSString).utf8String
    }

    private static func readMonoFloatSamples(from path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!

        guard let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat) else {
            throw NSError(domain: "SenseVoiceSwiftSmokeTest", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建音频转换器"])
        }

        let inputFrameCount = AVAudioFrameCount(file.length)
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inputFrameCount) else {
            return []
        }
        try file.read(into: inputBuffer)

        let ratio = targetFormat.sampleRate / file.processingFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio + 1024)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            return []
        }

        let provider = SingleBufferInputProvider(buffer: inputBuffer)
        var error: NSError?
        converter.convert(to: outputBuffer, error: &error, withInputFrom: provider.provideInput)
        if let error { throw error }

        guard let channel = outputBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
    }
}

private final class SingleBufferInputProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var consumed = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func provideInput(
        _ packetCount: AVAudioPacketCount,
        _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>
    ) -> AVAudioBuffer? {
        if consumed {
            status.pointee = .noDataNow
            return nil
        }
        consumed = true
        status.pointee = .haveData
        return buffer
    }
}
