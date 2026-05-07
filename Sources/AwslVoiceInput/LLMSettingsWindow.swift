import AppKit
import SwiftUI

@MainActor
final class LLMSettingsWindowController {
    private var window: NSWindow?
    private let store: LLMSettingsStore
    private let outputStore: OutputSettingsStore
    private let hotkeyStore: HotkeySettingsStore
    private let refiner = LLMRefiner()
    var onSaved: ((LLMSettings, OutputSettings, HotkeySettings) -> Void)?
    var onModelInstalled: (() -> Void)?
    var onModelSelectionChanged: (() -> Void)?

    init(store: LLMSettingsStore, outputStore: OutputSettingsStore, hotkeyStore: HotkeySettingsStore) {
        self.store = store
        self.outputStore = outputStore
        self.hotkeyStore = hotkeyStore
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = LLMSettingsView(
            initial: store.load(),
            outputInitial: outputStore.load(),
            hotkeyInitial: hotkeyStore.load(),
            refiner: refiner,
            onModelInstalled: { [weak self] in
                self?.onModelInstalled?()
            },
            onModelSelectionChanged: { [weak self] in
                self?.onModelSelectionChanged?()
            },
            onSave: { [weak self] settings, outputSettings, hotkeySettings in
                guard let self else { return }
                self.store.save(settings)
                self.outputStore.save(outputSettings)
                self.hotkeyStore.save(hotkeySettings)
                self.onSaved?(settings, outputSettings, hotkeySettings)
                self.window?.close()
            },
            onCancel: { [weak self] in
                self?.window?.close()
            }
        )

        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "语音输入设置"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 500, height: 520))
        win.center()
        win.delegate = WindowCloseObserver.shared

        window = win
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)

        WindowCloseObserver.shared.onClose = { [weak self] closed in
            guard self?.window === closed else { return }
            self?.window = nil
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

@MainActor
private final class WindowCloseObserver: NSObject, NSWindowDelegate {
    static let shared = WindowCloseObserver()
    var onClose: ((NSWindow) -> Void)?

    nonisolated func windowWillClose(_ notification: Notification) {
        nonisolated(unsafe) let object = notification.object
        Task { @MainActor in
            guard let window = object as? NSWindow else { return }
            self.onClose?(window)
        }
    }
}

private struct LLMSettingsView: View {
    @State private var baseURL: String
    @State private var apiKey: String
    @State private var model: String
    @State private var enabled: Bool
    @State private var useSenseVoiceITN: Bool
    @State private var insertSpaceBetweenCJKAndLatin: Bool
    @State private var endingPunctuation: String
    @State private var hotkey: HotkeySettings
    @State private var isRecordingHotkey = false
    @State private var selectedModelVariant: ModelVariant
    @State private var activeDownloadVariant: ModelVariant?
    @State private var downloadProgressFraction: Double?
    @State private var downloadPhaseText = ""
    @State private var modelDownloadError = ""
    @State private var modelInstallRefreshID = UUID()
    @State private var statusMessage: String = ""
    @State private var statusColor: Color = .secondary
    @State private var isTesting = false

    private let refiner: LLMRefiner
    private let onModelInstalled: () -> Void
    private let onModelSelectionChanged: () -> Void
    private let onSave: (LLMSettings, OutputSettings, HotkeySettings) -> Void
    private let onCancel: () -> Void

    init(
        initial: LLMSettings,
        outputInitial: OutputSettings,
        hotkeyInitial: HotkeySettings,
        refiner: LLMRefiner,
        onModelInstalled: @escaping () -> Void,
        onModelSelectionChanged: @escaping () -> Void,
        onSave: @escaping (LLMSettings, OutputSettings, HotkeySettings) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _baseURL = State(initialValue: initial.baseURL)
        _apiKey = State(initialValue: initial.apiKey)
        _model = State(initialValue: initial.model)
        _enabled = State(initialValue: initial.enabled)
        _useSenseVoiceITN = State(initialValue: outputInitial.useSenseVoiceITN)
        _insertSpaceBetweenCJKAndLatin = State(initialValue: outputInitial.insertSpaceBetweenCJKAndLatin)
        _endingPunctuation = State(initialValue: outputInitial.endingPunctuation)
        _hotkey = State(initialValue: hotkeyInitial)
        _selectedModelVariant = State(initialValue: ModelDownloader.selectedVariant())
        self.refiner = refiner
        self.onModelInstalled = onModelInstalled
        self.onModelSelectionChanged = onModelSelectionChanged
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionTitle("快捷键")

                    HStack(spacing: 10) {
                        Picker("触发键", selection: hotkeySelection) {
                            ForEach(HotkeySettings.presets, id: \.keyCode) { item in
                                Text(item.displayName).tag(item.keyCode)
                            }
                            if !HotkeySettings.presets.contains(where: { $0.keyCode == hotkey.keyCode }) {
                                Text("自定义：\(hotkey.displayName)").tag(hotkey.keyCode)
                            }
                        }
                        .frame(width: 220)

                        Button("自定义录入") { isRecordingHotkey = true }
                    }

                    Text(isRecordingHotkey ? "请按下要绑定的按键..." : "当前：\(hotkey.displayName)")
                        .font(.system(size: 12))
                        .foregroundStyle(isRecordingHotkey ? .orange : .secondary)

                    Divider()

                    sectionTitle("输出格式")

                    Toggle("启用 SenseVoice ITN（数字/标点归一化）", isOn: $useSenseVoiceITN)
                        .toggleStyle(.checkbox)
                        .help("关闭后会重启识别后端，并传入 --without-itn")

                    Toggle("中英文之间自动加空格", isOn: $insertSpaceBetweenCJKAndLatin)
                        .toggleStyle(.checkbox)

                    Picker("句末标点", selection: $endingPunctuation) {
                        Text("保留识别结果").tag(OutputSettings.endingPunctuationKeep)
                        Text("移除句末标点").tag(OutputSettings.endingPunctuationRemove)
                        Text("句号 。").tag("。")
                        Text("问号 ？").tag("？")
                        Text("感叹号 ！").tag("！")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()

                    sectionTitle("模型")

                    Text("默认不内置模型。模型会下载到 ~/Library/Application Support/AwslVoiceInput/models/sense-voice。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Text("模型类型")
                            .frame(width: 64, alignment: .leading)

                        Picker("", selection: selectedModelRawValue) {
                            ForEach(ModelVariant.allCases) { variant in
                                Text(modelPickerTitle(for: variant)).tag(variant.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 240)

                        Button(downloadButtonTitle) {
                            startModelDownload()
                        }
                        .disabled(activeDownloadVariant != nil)
                    }

                    Text(modelStatusText)
                        .font(.system(size: 12))
                        .foregroundStyle(modelStateColor)
                        .id(modelInstallRefreshID)

                    if activeDownloadVariant == selectedModelVariant {
                        modelProgressView
                    }

                    if !modelDownloadError.isEmpty {
                        Text(modelDownloadError)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }

                    Divider()

                    sectionTitle("LLM 润色")

                    Toggle("启用 LLM 润色", isOn: $enabled)
                        .toggleStyle(.checkbox)

                    field(label: "API Base URL", text: $baseURL, placeholder: "https://api.openai.com/v1")
                    secureField(label: "API Key", text: $apiKey)
                    field(label: "Model", text: $model, placeholder: "gpt-4o-mini")

                    HStack(spacing: 8) {
                        Button("测试") {
                            Task { await test() }
                        }
                        .disabled(isTesting)

                        if !statusMessage.isEmpty {
                            Text(statusMessage)
                                .font(.system(size: 11))
                                .foregroundStyle(statusColor)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }

                        Spacer()
                    }
                }
                .padding(20)
                .background(HotkeyRecorder(isRecording: $isRecordingHotkey, hotkey: $hotkey))
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 500, height: 520)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
    }

    private var hotkeySelection: Binding<Int64> {
        Binding(
            get: { hotkey.keyCode },
            set: { keyCode in
                if let preset = HotkeySettings.presets.first(where: { $0.keyCode == keyCode }) {
                    hotkey = preset
                    return
                }
                hotkey = HotkeySettings(keyCode: keyCode, displayName: HotkeyDisplayName.name(for: keyCode))
            }
        )
    }

    private var selectedModelRawValue: Binding<String> {
        Binding(
            get: { selectedModelVariant.rawValue },
            set: { rawValue in
                guard let variant = ModelVariant(rawValue: rawValue) else { return }
                let oldVariant = selectedModelVariant
                selectedModelVariant = variant
                ModelDownloader.saveSelectedVariant(variant)
                modelDownloadError = ""
                modelInstallRefreshID = UUID()
                if oldVariant != variant, ModelDownloader.isInstalled(variant) {
                    onModelSelectionChanged()
                }
            }
        )
    }

    private var modelStateColor: Color {
        if activeDownloadVariant == selectedModelVariant { return .blue }
        return ModelDownloader.isInstalled(selectedModelVariant) ? .green : .orange
    }

    private var modelStatusText: String {
        if let activeDownloadVariant {
            if activeDownloadVariant == selectedModelVariant {
                return "\(selectedModelVariant.displayName)：下载中"
            }
            let installText = ModelDownloader.isInstalled(selectedModelVariant) ? "已下载" : "未下载"
            return "\(selectedModelVariant.displayName)：\(installText)（正在下载 \(activeDownloadVariant.displayName)）"
        }

        return ModelDownloader.isInstalled(selectedModelVariant)
            ? "\(selectedModelVariant.displayName)：已下载"
            : "\(selectedModelVariant.displayName)：未下载"
    }

    private var downloadButtonTitle: String {
        guard let activeDownloadVariant else { return "下载所选模型" }
        return "下载中：\(activeDownloadVariant.displayName)"
    }

    private func modelPickerTitle(for variant: ModelVariant) -> String {
        let status = ModelDownloader.isInstalled(variant) ? "已下载" : "未下载"
        switch variant {
        case .int8:
            return "小模型 int8（约 228M，\(status)）"
        case .full:
            return "完整模型（约 894M，\(status)）"
        }
    }

    @ViewBuilder
    private var modelProgressView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let downloadProgressFraction {
                ProgressView(value: downloadProgressFraction, total: 1)
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }

            Text(downloadPhaseText.isEmpty ? "准备下载" : downloadPhaseText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func startModelDownload() {
        guard activeDownloadVariant == nil else { return }

        let variant = selectedModelVariant
        ModelDownloader.saveSelectedVariant(variant)
        activeDownloadVariant = variant
        downloadProgressFraction = nil
        downloadPhaseText = "准备下载"
        modelDownloadError = ""

        Task {
            do {
                try await ModelDownloader.install(variant) { progress in
                    Task { @MainActor in
                        guard activeDownloadVariant == variant else { return }
                        downloadProgressFraction = progress.fraction
                        downloadPhaseText = progress.displayText
                    }
                }
                activeDownloadVariant = nil
                downloadProgressFraction = nil
                downloadPhaseText = ""
                ModelDownloader.saveSelectedVariant(variant)
                modelInstallRefreshID = UUID()
                onModelInstalled()
            } catch {
                activeDownloadVariant = nil
                downloadProgressFraction = nil
                downloadPhaseText = ""
                modelDownloadError = "下载失败：\(error.localizedDescription)"
                NSLog("[AwslVoiceInput] 模型下载失败: \(error.localizedDescription)")
            }
        }
    }

    private func field(label: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .frame(width: 110, alignment: .trailing)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func secureField(label: String, text: Binding<String>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .frame(width: 110, alignment: .trailing)
            HStack(spacing: 4) {
                SecureField("", text: text)
                    .textFieldStyle(.roundedBorder)
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
    }

    private func save() {
        onSave(currentSettings(), currentOutputSettings(), hotkey)
    }

    private func currentSettings() -> LLMSettings {
        LLMSettings(
            enabled: enabled,
            baseURL: baseURL.trimmingCharacters(in: .whitespaces),
            apiKey: apiKey,
            model: model.trimmingCharacters(in: .whitespaces)
        )
    }

    private func currentOutputSettings() -> OutputSettings {
        OutputSettings(
            useSenseVoiceITN: useSenseVoiceITN,
            insertSpaceBetweenCJKAndLatin: insertSpaceBetweenCJKAndLatin,
            endingPunctuation: endingPunctuation
        )
    }

    private func test() async {
        let settings = currentSettings()
        guard settings.isConfigured else {
            statusMessage = "请先填写完整"
            statusColor = .orange
            return
        }
        isTesting = true
        statusMessage = "测试中…"
        statusColor = .secondary
        do {
            let output = try await refiner.refine("配森的杰森数据", settings: settings)
            statusMessage = "OK：\(output)"
            statusColor = .green
        } catch {
            statusMessage = "失败：\(error.localizedDescription)"
            statusColor = .red
        }
        isTesting = false
    }
}

private struct HotkeyRecorder: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var hotkey: HotkeySettings

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onKey = { keyCode in
            hotkey = HotkeySettings(keyCode: keyCode, displayName: HotkeyDisplayName.name(for: keyCode))
            isRecording = false
        }
        return view
    }

    func updateNSView(_ nsView: RecorderView, context: Context) {
        nsView.isRecording = isRecording
        if isRecording {
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    final class RecorderView: NSView {
        var isRecording = false
        var onKey: ((Int64) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }
            onKey?(Int64(event.keyCode))
        }

        override func flagsChanged(with event: NSEvent) {
            guard isRecording else {
                super.flagsChanged(with: event)
                return
            }
            onKey?(Int64(event.keyCode))
        }
    }
}
