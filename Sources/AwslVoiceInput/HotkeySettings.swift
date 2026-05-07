import AppKit
import Foundation

struct HotkeySettings: Equatable {
    var keyCode: Int64
    var displayName: String

    static let rightControl = HotkeySettings(keyCode: 0x3E, displayName: "右 Ctrl")
    static let f18 = HotkeySettings(keyCode: 0x4F, displayName: "F18")
    static let f19 = HotkeySettings(keyCode: 0x50, displayName: "F19")
    static let presets: [HotkeySettings] = [.rightControl, .f18, .f19]
}

@MainActor
final class HotkeySettingsStore {
    private let defaults = UserDefaults.standard
    private let keyCodeKey = "hotkey.keyCode"
    private let displayNameKey = "hotkey.displayName"

    func load() -> HotkeySettings {
        let storedKeyCode = defaults.object(forKey: keyCodeKey) as? Int64
        let keyCode = storedKeyCode ?? HotkeySettings.rightControl.keyCode
        let displayName = defaults.string(forKey: displayNameKey) ?? HotkeySettings.rightControl.displayName
        return HotkeySettings(keyCode: keyCode, displayName: displayName)
    }

    func save(_ settings: HotkeySettings) {
        defaults.set(settings.keyCode, forKey: keyCodeKey)
        defaults.set(settings.displayName, forKey: displayNameKey)
    }
}

enum HotkeyDisplayName {
    static func name(for keyCode: Int64) -> String {
        switch keyCode {
        case 0x3B: return "左 Ctrl"
        case 0x3E: return "右 Ctrl"
        case 0x3A: return "左 Option"
        case 0x3D: return "右 Option"
        case 0x37: return "左 Command"
        case 0x36: return "右 Command"
        case 0x38: return "左 Shift"
        case 0x3C: return "右 Shift"
        case 0x31: return "Space"
        case 0x24: return "Return"
        case 0x30: return "Tab"
        case 0x35: return "Esc"
        default: return "Key \(keyCode)"
        }
    }
}
