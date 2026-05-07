import Foundation

enum ModelVariant: String, CaseIterable, Identifiable, Hashable {
    case int8
    case full

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .int8: return "小模型 int8"
        case .full: return "完整模型"
        }
    }

    fileprivate var archiveURL: String {
        switch self {
        case .int8:
            return "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2"
        case .full:
            return "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2"
        }
    }

    fileprivate var extractedDirectoryName: String {
        switch self {
        case .int8: return "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
        case .full: return "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
        }
    }

    var modelFileName: String {
        switch self {
        case .int8: return "model.int8.onnx"
        case .full: return "model.onnx"
        }
    }
}

enum ModelInstallState {
    case notDownloaded
    case downloaded(ModelVariant)
    case unknown

    var displayText: String {
        switch self {
        case .notDownloaded: return "未下载"
        case .downloaded(let variant): return "已下载：\(variant.displayName)"
        case .unknown: return "已下载：未知模型"
        }
    }
}

enum ModelDownloadError: LocalizedError {
    case failed(Int32, String)
    case invalidURL(String)
    case missingDownloadedFile
    case missingExtractedDirectory(String)

    var errorDescription: String? {
        switch self {
        case .failed(let status, let output):
            return "模型下载失败，退出码 \(status): \(output)"
        case .invalidURL(let value):
            return "模型下载地址无效: \(value)"
        case .missingDownloadedFile:
            return "模型下载文件不存在"
        case .missingExtractedDirectory(let value):
            return "模型解压目录不存在: \(value)"
        }
    }
}

struct ModelDownloadProgress: Sendable {
    enum Phase: Sendable {
        case preparing
        case downloading
        case extracting
        case installing
    }

    let phase: Phase
    let receivedBytes: Int64
    let totalBytes: Int64

    var fraction: Double? {
        guard totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }

    var displayText: String {
        switch phase {
        case .preparing:
            return "准备下载"
        case .downloading:
            guard let fraction else { return "下载中" }
            return "下载中 \(Int(fraction * 100))%"
        case .extracting:
            return "解压中"
        case .installing:
            return "安装中"
        }
    }
}

enum ModelDownloader {
    private static let selectedVariantKey = "model.selectedVariant"

    static var defaultModelDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AwslVoiceInput/models/sense-voice")
            .path
    }

    static func selectedVariant() -> ModelVariant {
        let rawValue = UserDefaults.standard.string(forKey: selectedVariantKey)
        if let rawValue, let variant = ModelVariant(rawValue: rawValue) {
            return variant
        }

        if case .downloaded(let variant) = installState() {
            return variant
        }

        return .int8
    }

    static func saveSelectedVariant(_ variant: ModelVariant) {
        UserDefaults.standard.set(variant.rawValue, forKey: selectedVariantKey)
    }

    static func installState() -> ModelInstallState {
        let fm = FileManager.default
        let dir = defaultModelDirectory
        let tokens = (dir as NSString).appendingPathComponent("tokens.txt")
        let int8 = (dir as NSString).appendingPathComponent("model.int8.onnx")
        let full = (dir as NSString).appendingPathComponent("model.onnx")

        guard fm.fileExists(atPath: tokens) else { return .notDownloaded }
        if fm.fileExists(atPath: int8) { return .downloaded(.int8) }
        if fm.fileExists(atPath: full) { return .downloaded(.full) }
        return .unknown
    }

    static func isInstalled(_ variant: ModelVariant) -> Bool {
        let fm = FileManager.default
        let dir = defaultModelDirectory
        let tokens = (dir as NSString).appendingPathComponent("tokens.txt")
        let model = (dir as NSString).appendingPathComponent(variant.modelFileName)
        return fm.fileExists(atPath: tokens) && fm.fileExists(atPath: model)
    }

    static func install(
        _ variant: ModelVariant,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void = { _ in }
    ) async throws {
        onProgress(ModelDownloadProgress(phase: .preparing, receivedBytes: 0, totalBytes: 0))

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("AwslVoiceInput-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let archive = tmp.appendingPathComponent("model.tar.bz2")
        try await downloadArchive(for: variant, to: archive, onProgress: onProgress)

        onProgress(ModelDownloadProgress(phase: .extracting, receivedBytes: 0, totalBytes: 0))
        try extract(archive: archive, to: tmp)

        onProgress(ModelDownloadProgress(phase: .installing, receivedBytes: 0, totalBytes: 0))
        try installExtractedModel(variant, from: tmp)
    }

    private static func downloadArchive(
        for variant: ModelVariant,
        to destination: URL,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        guard let url = URL(string: variant.archiveURL) else {
            throw ModelDownloadError.invalidURL(variant.archiveURL)
        }

        let delegate = ModelDownloadDelegate(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        delegate.session = session
        defer {
            session.finishTasksAndInvalidate()
            delegate.session = nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let task = session.downloadTask(with: request)
        try await delegate.start(task)

        guard FileManager.default.fileExists(atPath: destination.path) else {
            throw ModelDownloadError.missingDownloadedFile
        }
    }

    private static func extract(archive: URL, to destination: URL) throws {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xjf", archive.path, "-C", destination.path]
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        try process.run()
        process.waitUntilExit()

        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw ModelDownloadError.failed(process.terminationStatus, output)
        }
    }

    private static func installExtractedModel(_ variant: ModelVariant, from tmp: URL) throws {
        let fm = FileManager.default
        let source = tmp.appendingPathComponent(variant.extractedDirectoryName, isDirectory: true)
        guard fm.fileExists(atPath: source.path) else {
            throw ModelDownloadError.missingExtractedDirectory(source.path)
        }

        let target = URL(fileURLWithPath: defaultModelDirectory, isDirectory: true)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)

        try fm.copyItem(at: source.appendingPathComponent("tokens.txt"), to: target.appendingPathComponent("tokens.txt"))
        try fm.copyItem(at: source.appendingPathComponent(variant.modelFileName), to: target.appendingPathComponent(variant.modelFileName))

        for optionalFile in ["LICENSE", "README.md"] {
            let sourceFile = source.appendingPathComponent(optionalFile)
            guard fm.fileExists(atPath: sourceFile.path) else { continue }
            try? fm.copyItem(at: sourceFile, to: target.appendingPathComponent(optionalFile))
        }
    }
}

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var session: URLSession?

    private let destination: URL
    private let onProgress: @Sendable (ModelDownloadProgress) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var downloadedFileError: Error?

    init(destination: URL, onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(_ task: URLSessionDownloadTask) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                self.continuation = continuation
            }
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(
            ModelDownloadProgress(
                phase: .downloading,
                receivedBytes: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite
            )
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if let response = downloadTask.response as? HTTPURLResponse,
               !(200..<300).contains(response.statusCode) {
                downloadedFileError = ModelDownloadError.failed(Int32(response.statusCode), "HTTP \(response.statusCode)")
                return
            }

            let fm = FileManager.default
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: location, to: destination)
        } catch {
            downloadedFileError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = error ?? downloadedFileError
        let continuation = lock.withLock {
            let value = self.continuation
            self.continuation = nil
            return value
        }

        if let result {
            continuation?.resume(throwing: result)
            return
        }
        continuation?.resume()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
