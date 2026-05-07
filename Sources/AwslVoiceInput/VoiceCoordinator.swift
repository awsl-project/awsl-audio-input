import AppKit
import ApplicationServices
import Foundation

@MainActor
final class VoiceCoordinator {
    private let overlay = CapsuleOverlay()
    private let monitor = RightControlMonitor()
    private let audio = AudioCapture()
    private let injector = TextInjector()
    private let statusItem = StatusItemController()
    private let llmStore = LLMSettingsStore()
    private let outputStore = OutputSettingsStore()
    private let hotkeyStore = HotkeySettingsStore()
    private let refiner = LLMRefiner()
    private lazy var settingsWindow = LLMSettingsWindowController(store: llmStore, outputStore: outputStore, hotkeyStore: hotkeyStore)
    private var bridge: SenseVoiceBridge?

    private var llmSettings: LLMSettings = .default
    private var outputSettings: OutputSettings = .default
    private var hotkeySettings: HotkeySettings = .rightControl
    private var latestPartial: String = ""
    private var isRecording = false
    private let voiceRMSFloor: Float = 0.010
    private let minimumVoicedDuration: TimeInterval = 0.12
    private let recognitionSampleRate: Double = 16_000
    private var hasPassedVoiceGate = false
    private var pendingVoiceBuffers: [Data] = []
    private var pendingVoiceDuration: TimeInterval = 0

    func start() {
        promptPermissions()
        NSLog(
            "[AwslVoiceInput] permissions ax=\(AXIsProcessTrusted()) listen=\(CGPreflightListenEventAccess()) post=\(CGPreflightPostEventAccess())"
        )
        InjectionLog.write(
            "startup permissions ax=\(AXIsProcessTrusted()) listen=\(CGPreflightListenEventAccess()) post=\(CGPreflightPostEventAccess())"
        )
        InjectionLog.write("voice gate rmsFloor=\(voiceRMSFloor) minDuration=\(minimumVoicedDuration)")

        llmSettings = llmStore.load()
        outputSettings = outputStore.load()
        hotkeySettings = hotkeyStore.load()
        statusItem.install(hotkey: hotkeySettings)
        statusItem.onOpenLLMSettings = { [weak self] in self?.openSettings() }
        statusItem.onQuit = { [weak self] in self?.stop() }
        settingsWindow.onModelInstalled = { [weak self] in self?.restartBackend() }
        settingsWindow.onModelSelectionChanged = { [weak self] in self?.restartBackend() }
        settingsWindow.onSaved = { [weak self] settings, outputSettings, hotkeySettings in
            guard let self else { return }
            let shouldRestartBackend = self.outputSettings.useSenseVoiceITN != outputSettings.useSenseVoiceITN
            let shouldRestartHotkey = self.hotkeySettings != hotkeySettings
            self.llmSettings = settings
            self.outputSettings = outputSettings
            self.hotkeySettings = hotkeySettings
            self.statusItem.updateHotkey(hotkeySettings)
            if shouldRestartBackend {
                self.restartBackend()
            }
            if shouldRestartHotkey {
                self.restartHotkeyMonitor()
            }
        }

        do {
            let bridge = try makeBridge()
            self.bridge = bridge
            try bridge.launch(
                onPartial: { [weak self] text in self?.handlePartial(text) },
                onFinal: { [weak self] text in self?.handleFinal(text) },
                onError: { [weak self] message in self?.handleBackendError(message) }
            )
        } catch {
            NSLog("[AwslVoiceInput] 后端启动失败: \(error.localizedDescription)")
        }

        startHotkeyMonitor()
    }

    private func startHotkeyMonitor() {
        monitor.start(hotkey: hotkeySettings) { [weak self] pressed in
            self?.handleHotkey(pressed: pressed)
        }
    }

    private func restartHotkeyMonitor() {
        if isRecording { return }
        monitor.stop()
        startHotkeyMonitor()
    }

    func stop() {
        monitor.stop()
        audio.stop()
        bridge?.shutdown()
        bridge = nil
    }

    private func handleHotkey(pressed: Bool) {
        if pressed {
            beginRecording()
        } else {
            endRecording()
        }
    }

    private func beginRecording() {
        if isRecording { return }
        guard let bridge else {
            NSLog("[AwslVoiceInput] 后端未就绪")
            overlay.showMessage("后端未就绪", dismissAfter: 1.6)
            return
        }

        latestPartial = ""
        resetVoiceGate()
        overlay.showListening()

        do {
            try audio.start { [weak self] data, rms in
                self?.handleAudio(data: data, rms: rms)
            }
        } catch {
            NSLog("[AwslVoiceInput] 录音启动失败: \(error.localizedDescription)")
            overlay.showMessage(error.localizedDescription, dismissAfter: 1.6)
            return
        }

        _ = bridge.startSession()
        isRecording = true
    }

    private func endRecording() {
        if !isRecording { return }
        isRecording = false

        audio.stop()
        bridge?.finishSession()

        if llmSettings.enabled && llmSettings.isConfigured {
            overlay.showRefining()
        }
    }

    private func handleAudio(data: Data, rms: Float) {
        overlay.viewModel.ingest(rms: rms)
        guard shouldSendAudio(data: data, rms: rms) else { return }
        bridge?.sendAudio(data)
    }

    private func handlePartial(_ text: String) {
        latestPartial = text
        overlay.updateText(text)
    }

    private func handleFinal(_ text: String) {
        let raw = text.isEmpty ? latestPartial : text
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            overlay.dismiss()
            return
        }

        if llmSettings.enabled && llmSettings.isConfigured {
            overlay.showRefining()
            Task { [weak self, llmSettings, refiner] in
                let refined: String
                do {
                    refined = try await refiner.refine(trimmed, settings: llmSettings)
                } catch {
                    NSLog("[AwslVoiceInput] 润色失败: \(error.localizedDescription)")
                    refined = trimmed
                }
                await MainActor.run {
                    self?.commit(text: refined)
                }
            }
        } else {
            commit(text: trimmed)
        }
    }

    private func commit(text: String) {
        let formatted = OutputTextFormatter.format(text, settings: outputSettings)
        overlay.dismiss()
        injector.inject(formatted)
    }

    private func handleBackendError(_ message: String) {
        NSLog("[AwslVoiceInput][backend] \(message)")
    }

    private func restartBackend() {
        if isRecording { return }
        bridge?.shutdown()
        bridge = nil

        do {
            let bridge = try makeBridge()
            self.bridge = bridge
            try bridge.launch(
                onPartial: { [weak self] text in self?.handlePartial(text) },
                onFinal: { [weak self] text in self?.handleFinal(text) },
                onError: { [weak self] message in self?.handleBackendError(message) }
            )
            InjectionLog.write("backend restarted useITN=\(outputSettings.useSenseVoiceITN)")
        } catch {
            NSLog("[AwslVoiceInput] 后端重启失败: \(error.localizedDescription)")
            overlay.showMessage("后端重启失败", dismissAfter: 1.6)
        }
    }

    private func shouldSendAudio(data: Data, rms: Float) -> Bool {
        if hasPassedVoiceGate { return true }

        guard rms >= voiceRMSFloor else {
            resetVoiceGate()
            return false
        }

        pendingVoiceBuffers.append(data)
        pendingVoiceDuration += audioDuration(for: data)
        guard pendingVoiceDuration >= minimumVoicedDuration else { return false }

        hasPassedVoiceGate = true
        InjectionLog.write("voice gate opened rms=\(rms) buffered=\(pendingVoiceBuffers.count)")
        for buffer in pendingVoiceBuffers {
            bridge?.sendAudio(buffer)
        }
        pendingVoiceBuffers.removeAll()
        pendingVoiceDuration = 0
        return false
    }

    private func resetVoiceGate() {
        hasPassedVoiceGate = false
        pendingVoiceBuffers.removeAll()
        pendingVoiceDuration = 0
    }

    private func audioDuration(for data: Data) -> TimeInterval {
        let sampleCount = Double(data.count) / Double(MemoryLayout<Float>.size)
        return sampleCount / recognitionSampleRate
    }

    private func openSettings() {
        settingsWindow.show()
    }

    private func promptPermissions() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
    }

    private func makeBridge() throws -> SenseVoiceBridge {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default

        let modelDir = env["AWSL_MODEL_DIR"] ?? findModelDir(fileManager: fm)
        guard fm.fileExists(atPath: modelDir) else {
            throw NSError(domain: "AwslVoiceInput", code: -22, userInfo: [NSLocalizedDescriptionKey: "找不到模型目录: \(modelDir)"])
        }

        return SenseVoiceBridge(
            modelDir: modelDir,
            preferredModelVariant: ModelDownloader.selectedVariant(),
            useITN: outputSettings.useSenseVoiceITN
        )
    }

    private func projectRoot() -> String {
        if let resourcePath = Bundle.main.path(forResource: "project-root", ofType: "txt"),
           let root = try? String(contentsOfFile: resourcePath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !root.isEmpty {
            return root
        }

        let bundlePath = Bundle.main.bundlePath
        if bundlePath.hasSuffix(".app") {
            let parent = (bundlePath as NSString).deletingLastPathComponent
            let dist = (parent as NSString).lastPathComponent
            if dist == "dist" {
                return (parent as NSString).deletingLastPathComponent
            }
        }
        return FileManager.default.currentDirectoryPath
    }

    private func findModelDir(fileManager fm: FileManager) -> String {
        let appSupport = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AwslVoiceInput/models/sense-voice")
            .path
        if isValidModelDir(appSupport, fileManager: fm) {
            return appSupport
        }

        if let resourcePath = Bundle.main.resourcePath {
            let bundled = (resourcePath as NSString).appendingPathComponent("Models/sense-voice")
            if isValidModelDir(bundled, fileManager: fm) {
                return bundled
            }
        }

        let root = projectRoot()
        let repoModelDir = (root as NSString).appendingPathComponent("models/sense-voice")
        if isValidModelDir(repoModelDir, fileManager: fm) {
            return repoModelDir
        }
        return appSupport
    }

    private func isValidModelDir(_ path: String, fileManager fm: FileManager) -> Bool {
        let int8 = (path as NSString).appendingPathComponent("model.int8.onnx")
        let full = (path as NSString).appendingPathComponent("model.onnx")
        let tokens = (path as NSString).appendingPathComponent("tokens.txt")
        return fm.fileExists(atPath: tokens) && (fm.fileExists(atPath: int8) || fm.fileExists(atPath: full))
    }
}
