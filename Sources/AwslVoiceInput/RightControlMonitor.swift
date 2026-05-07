import AppKit
import CoreGraphics

@MainActor
final class RightControlMonitor {
    typealias Handler = @MainActor (Bool) -> Void

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var handler: Handler?
    private var hotkey: HotkeySettings = .rightControl
    private var isPressed = false

    func start(hotkey: HotkeySettings, handler: @escaping Handler) {
        stop()
        self.hotkey = hotkey
        self.handler = handler

        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: refcon
        ) else {
            NSLog("[AwslVoiceInput] CGEvent.tapCreate 失败，已启用 NSEvent 备用监听")
            startNSEventFallback()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        startNSEventFallback()
        NSLog("[AwslVoiceInput] hotkey \(hotkey.displayName) 监听已启动")
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        eventTap = nil
        runLoopSource = nil
        globalMonitor = nil
        localMonitor = nil
        handler = nil
        isPressed = false
    }

    private func startNSEventFallback() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            Task { @MainActor in
                self?.handle(event)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            Task { @MainActor in
                self?.handle(event)
            }
            return event
        }
    }

    fileprivate func handle(_ event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == hotkey.keyCode else { return }

        let pressed: Bool
        if event.type == .flagsChanged {
            pressed = isModifierPressed(in: event.flags)
        } else {
            pressed = event.type == .keyDown
        }
        notifyIfChanged(pressed: pressed)
    }

    private func handle(_ event: NSEvent) {
        guard Int64(event.keyCode) == hotkey.keyCode else { return }

        let pressed: Bool
        if event.type == .flagsChanged {
            pressed = isModifierPressed(in: event.modifierFlags)
        } else {
            pressed = event.type == .keyDown
        }
        notifyIfChanged(pressed: pressed)
    }

    private func notifyIfChanged(pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        NSLog("[AwslVoiceInput] hotkey \(hotkey.displayName) \(pressed ? "down" : "up")")

        guard let handler else { return }
        Task { @MainActor in
            handler(pressed)
        }
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let monitor = Unmanaged<RightControlMonitor>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async {
                if let tap = monitor.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged || type == .keyDown || type == .keyUp {
            let monitor = Unmanaged<RightControlMonitor>.fromOpaque(refcon).takeUnretainedValue()
            nonisolated(unsafe) let captured = event
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    monitor.handle(captured)
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func isModifierPressed(in flags: CGEventFlags) -> Bool {
        switch hotkey.keyCode {
        case 0x3B, 0x3E: return flags.contains(.maskControl)
        case 0x3A, 0x3D: return flags.contains(.maskAlternate)
        case 0x37, 0x36: return flags.contains(.maskCommand)
        case 0x38, 0x3C: return flags.contains(.maskShift)
        default: return true
        }
    }

    private func isModifierPressed(in flags: NSEvent.ModifierFlags) -> Bool {
        switch hotkey.keyCode {
        case 0x3B, 0x3E: return flags.contains(.control)
        case 0x3A, 0x3D: return flags.contains(.option)
        case 0x37, 0x36: return flags.contains(.command)
        case 0x38, 0x3C: return flags.contains(.shift)
        default: return true
        }
    }
}
