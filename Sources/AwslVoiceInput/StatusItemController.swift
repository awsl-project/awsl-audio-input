import AppKit

@MainActor
final class StatusItemController {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var hintItem: NSMenuItem?

    var onOpenLLMSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    func install(hotkey: HotkeySettings) {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "mic.circle.fill", accessibilityDescription: "AWSL语音输入")
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let title = NSMenuItem(title: "AWSL语音输入", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        let hint = NSMenuItem(title: hintTitle(for: hotkey), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        hintItem = hint
        menu.addItem(.separator())

        let settings = NSMenuItem(title: "设置...", action: #selector(openLLMSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    func updateHotkey(_ hotkey: HotkeySettings) {
        hintItem?.title = hintTitle(for: hotkey)
    }

    private func hintTitle(for hotkey: HotkeySettings) -> String {
        "按住\(hotkey.displayName)录音，松开输入"
    }

    @objc private func openLLMSettings() {
        onOpenLLMSettings?()
    }

    @objc private func quitApp() {
        onQuit?()
        NSApp.terminate(nil)
    }
}
