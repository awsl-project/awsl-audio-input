import CSherpaOnnx
import Foundation

@MainActor
final class SenseVoiceBridge {
    typealias PartialHandler = @MainActor (String) -> Void
    typealias FinalHandler = @MainActor (String) -> Void
    typealias ErrorHandler = @MainActor (String) -> Void

    private let modelDir: String
    private let preferredModelVariant: ModelVariant
    private let useITN: Bool
    private let partialIntervalSamples = Int(0.55 * 16_000)
    private let minPartialSamples = Int(0.75 * 16_000)
    private let decodeQueue = DispatchQueue(label: "local.awsl.AwslVoiceInput.sensevoice-swift")

    private var recognizer: SwiftSenseVoiceRecognizer?
    private var currentSession: String?
    private var samples: [Float] = []
    private var lastPartialLength = 0
    private var lastPartialText = ""
    private var isDecodingPartial = false
    private var partialHandler: PartialHandler?
    private var finalHandler: FinalHandler?
    private var errorHandler: ErrorHandler?

    init(modelDir: String, preferredModelVariant: ModelVariant, useITN: Bool) {
        self.modelDir = modelDir
        self.preferredModelVariant = preferredModelVariant
        self.useITN = useITN
    }

    func launch(
        onPartial: @escaping PartialHandler,
        onFinal: @escaping FinalHandler,
        onError: @escaping ErrorHandler
    ) throws {
        if recognizer != nil { return }

        partialHandler = onPartial
        finalHandler = onFinal
        errorHandler = onError
        recognizer = try SwiftSenseVoiceRecognizer(
            modelDir: modelDir,
            preferredModelVariant: preferredModelVariant,
            useITN: useITN
        )
        InjectionLog.write("sensevoice backend=swift-capi useITN=\(useITN)")
    }

    func shutdown() {
        recognizer = nil
        currentSession = nil
        samples.removeAll()
        lastPartialLength = 0
        lastPartialText = ""
        isDecodingPartial = false
    }

    func startSession() -> String {
        let session = UUID().uuidString
        currentSession = session
        samples.removeAll()
        lastPartialLength = 0
        lastPartialText = ""
        isDecodingPartial = false
        return session
    }

    func sendAudio(_ data: Data) {
        guard currentSession != nil else { return }

        let chunk = floats(from: data)
        if chunk.isEmpty { return }

        samples.append(contentsOf: chunk)
        guard samples.count >= minPartialSamples else { return }
        guard samples.count - lastPartialLength >= partialIntervalSamples else { return }
        if isDecodingPartial { return }

        isDecodingPartial = true
        let session = currentSession
        let snapshot = samples
        lastPartialLength = snapshot.count
        decode(snapshot, session: session, isFinal: false)
    }

    func finishSession() {
        guard let session = currentSession else { return }
        let snapshot = samples
        currentSession = nil
        samples.removeAll()
        isDecodingPartial = false
        decode(snapshot, session: session, isFinal: true)
    }

    private func decode(_ samples: [Float], session: String?, isFinal: Bool) {
        guard let recognizer else {
            errorHandler?("Swift SenseVoice 未初始化")
            if isFinal { finalHandler?("") }
            return
        }

        decodeQueue.async { [weak self, recognizer, samples, session, isFinal] in
            let result: Result<String, Error>
            do {
                result = .success(try recognizer.decode(samples: samples))
            } catch {
                result = .failure(error)
            }

            Task { @MainActor [weak self] in
                self?.handleDecodeResult(result, session: session, isFinal: isFinal)
            }
        }
    }

    private func handleDecodeResult(_ result: Result<String, Error>, session: String?, isFinal: Bool) {
        if !isFinal {
            isDecodingPartial = false
        }

        switch result {
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isFinal {
                finalHandler?(trimmed)
                return
            }

            guard session == currentSession else { return }
            guard !trimmed.isEmpty, trimmed != lastPartialText else { return }
            lastPartialText = trimmed
            partialHandler?(trimmed)
        case .failure(let error):
            errorHandler?("Swift SenseVoice 解码失败: \(error.localizedDescription)")
            if isFinal {
                finalHandler?("")
            }
        }
    }

    private func floats(from data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.size
        if count == 0 { return [] }

        return data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: Float.self).baseAddress else { return [] }
            return Array(UnsafeBufferPointer(start: baseAddress, count: count))
        }
    }
}

private enum SwiftSenseVoiceError: LocalizedError {
    case missingModel(String)
    case missingTokens(String)
    case createRecognizerFailed
    case createStreamFailed
    case createResultFailed

    var errorDescription: String? {
        switch self {
        case .missingModel(let path): return "找不到 SenseVoice 模型: \(path)"
        case .missingTokens(let path): return "找不到 tokens.txt: \(path)"
        case .createRecognizerFailed: return "创建 sherpa-onnx recognizer 失败"
        case .createStreamFailed: return "创建 sherpa-onnx stream 失败"
        case .createResultFailed: return "读取 sherpa-onnx 结果失败"
        }
    }
}

private final class SwiftSenseVoiceRecognizer: @unchecked Sendable {
    private let recognizer: OpaquePointer

    init(modelDir: String, preferredModelVariant: ModelVariant, useITN: Bool) throws {
        let modelURL = URL(fileURLWithPath: modelDir)
        let preferredModelPath = modelURL.appendingPathComponent(preferredModelVariant.modelFileName).path
        let fallbackVariant: ModelVariant = preferredModelVariant == .int8 ? .full : .int8
        let fallbackModelPath = modelURL.appendingPathComponent(fallbackVariant.modelFileName).path
        let modelPath = FileManager.default.fileExists(atPath: preferredModelPath)
            ? preferredModelPath
            : fallbackModelPath
        let tokensPath = modelURL.appendingPathComponent("tokens.txt").path

        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw SwiftSenseVoiceError.missingModel(modelPath)
        }
        guard FileManager.default.fileExists(atPath: tokensPath) else {
            throw SwiftSenseVoiceError.missingTokens(tokensPath)
        }

        var created: OpaquePointer?
        modelPath.withCString { modelCString in
            tokensPath.withCString { tokensCString in
                "auto".withCString { languageCString in
                    "cpu".withCString { providerCString in
                        "greedy_search".withCString { decodingCString in
                            var config = SherpaOnnxOfflineRecognizerConfig()
                            config.feat_config.sample_rate = 16_000
                            config.feat_config.feature_dim = 80
                            config.model_config.sense_voice.model = modelCString
                            config.model_config.sense_voice.language = languageCString
                            config.model_config.sense_voice.use_itn = useITN ? 1 : 0
                            config.model_config.tokens = tokensCString
                            config.model_config.provider = providerCString
                            config.model_config.num_threads = 4
                            config.decoding_method = decodingCString
                            config.max_active_paths = 4
                            created = SherpaOnnxCreateOfflineRecognizer(&config)
                        }
                    }
                }
            }
        }

        guard let created else {
            throw SwiftSenseVoiceError.createRecognizerFailed
        }
        recognizer = created
        InjectionLog.write("sensevoice model=\(modelPath)")
    }

    deinit {
        SherpaOnnxDestroyOfflineRecognizer(recognizer)
    }

    func decode(samples: [Float]) throws -> String {
        if samples.isEmpty { return "" }

        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else {
            throw SwiftSenseVoiceError.createStreamFailed
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }

        samples.withUnsafeBufferPointer { buffer in
            SherpaOnnxAcceptWaveformOffline(stream, 16_000, buffer.baseAddress, Int32(buffer.count))
        }
        SherpaOnnxDecodeOfflineStream(recognizer, stream)

        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw SwiftSenseVoiceError.createResultFailed
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }

        guard let text = result.pointee.text else { return "" }
        return String(cString: text)
    }
}
