import AppKit
import ApplicationServices

@MainActor
final class TextInjector {
    private struct FocusedElementSnapshot {
        let bundleIdentifier: String?
        let role: String?
        let value: String?
        let isEditable: Bool
        let hasFocusedElement: Bool
    }

    func inject(_ text: String) {
        if text.isEmpty { return }

        InjectionLog.write("inject start count=\(text.count)")
        InjectionLog.write(
            "permissions ax=\(AXIsProcessTrusted()) post=\(CGPreflightPostEventAccess()) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")"
        )
        injectViaUnicodeEvents(text)
    }

    private func injectViaUnicodeEvents(_ text: String) {
        let before = captureFocusedElementSnapshot()

        guard postUnicodeText(text) else { return }
        usleep(220_000)

        let after = captureFocusedElementSnapshot()
        let inserted = inferInserted(before: before, after: after)
        InjectionLog.write("inject outcome=\(inserted ? "inserted" : "sentByUnicodeEvents")")
    }

    private func postUnicodeText(_ text: String) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            InjectionLog.write("unicode event source create failed")
            return false
        }

        for chunk in unicodeChunks(from: text) {
            var units = Array(chunk.utf16)
            guard !units.isEmpty else { continue }
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                InjectionLog.write("unicode event create failed")
                return false
            }

            keyDown.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            keyUp.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
            usleep(8_000)
        }

        InjectionLog.write("type posted strategy=unicode-cgevent")
        return true
    }

    private func unicodeChunks(from text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        var currentUnitCount = 0
        let maxUnits = 12

        for character in text {
            let unitCount = character.utf16.count
            if currentUnitCount + unitCount > maxUnits {
                if !current.isEmpty {
                    chunks.append(current)
                }
                current = ""
                currentUnitCount = 0
            }

            current.append(character)
            currentUnitCount += unitCount
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private func captureFocusedElementSnapshot() -> FocusedElementSnapshot? {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let bundleIdentifier = frontmostApp?.bundleIdentifier

        guard AXIsProcessTrusted() else {
            return FocusedElementSnapshot(
                bundleIdentifier: bundleIdentifier,
                role: nil,
                value: nil,
                isEditable: false,
                hasFocusedElement: false
            )
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.5)
        var focusedValue: CFTypeRef?
        var status = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        if (status != .success || focusedValue == nil), let frontmostApp {
            enableEnhancedAX(for: frontmostApp)
            usleep(30_000)
            status = AXUIElementCopyAttributeValue(
                systemWide,
                kAXFocusedUIElementAttribute as CFString,
                &focusedValue
            )
        }

        if status != .success || focusedValue == nil, let frontmostApp {
            if let element = findEditableElement(in: frontmostApp) {
                return snapshot(from: element, bundleIdentifier: bundleIdentifier)
            }
            InjectionLog.write("ax focused unavailable status=\(status.rawValue) bundle=\(bundleIdentifier ?? "nil")")
            return FocusedElementSnapshot(
                bundleIdentifier: bundleIdentifier,
                role: nil,
                value: nil,
                isEditable: false,
                hasFocusedElement: false
            )
        }

        let element = unsafeDowncast(focusedValue!, to: AXUIElement.self)
        return snapshot(from: element, bundleIdentifier: bundleIdentifier)
    }

    private func enableEnhancedAX(for app: NSRunningApplication) {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.3)
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &windowValue
        ) == .success, let windowValue else { return }

        let window = unsafeDowncast(windowValue, to: AXUIElement.self)
        AXUIElementSetAttributeValue(
            window,
            "AXEnhancedUserInterface" as CFString,
            true as CFTypeRef
        )
    }

    private func findEditableElement(in app: NSRunningApplication) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)

        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &windowValue
        ) == .success, let windowValue else {
            return nil
        }

        let window = unsafeDowncast(windowValue, to: AXUIElement.self)
        return findEditableChild(in: window, depth: 0, maxDepth: 8)
    }

    private func findEditableChild(in element: AXUIElement, depth: Int, maxDepth: Int) -> AXUIElement? {
        if depth > maxDepth { return nil }

        let role = copyStringAttribute(kAXRoleAttribute as CFString, from: element)
        if isEditableRole(role) ||
            isAttributeSettable(kAXSelectedTextRangeAttribute as CFString, on: element) ||
            isAttributeSettable(kAXValueAttribute as CFString, on: element) {
            return element
        }

        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &childrenValue
        ) == .success, let children = childrenValue as? [AXUIElement] else {
            return nil
        }

        for child in children {
            if let found = findEditableChild(in: child, depth: depth + 1, maxDepth: maxDepth) {
                return found
            }
        }

        return nil
    }

    private func snapshot(from element: AXUIElement, bundleIdentifier: String?) -> FocusedElementSnapshot {
        AXUIElementSetMessagingTimeout(element, 0.5)
        let role = copyStringAttribute(kAXRoleAttribute as CFString, from: element)
        let value = copyStringAttribute(kAXValueAttribute as CFString, from: element)
        let isEditable = isEditableRole(role) ||
            isAttributeSettable(kAXSelectedTextRangeAttribute as CFString, on: element) ||
            isAttributeSettable(kAXValueAttribute as CFString, on: element)

        return FocusedElementSnapshot(
            bundleIdentifier: bundleIdentifier,
            role: role,
            value: value,
            isEditable: isEditable,
            hasFocusedElement: true
        )
    }

    private func inferInserted(before: FocusedElementSnapshot?, after: FocusedElementSnapshot?) -> Bool {
        logSnapshot("before", before)
        logSnapshot("after", after)

        guard let before, let after else { return true }
        if before.bundleIdentifier == nil && after.bundleIdentifier == nil { return false }
        if !before.hasFocusedElement || !after.hasFocusedElement { return false }
        if let beforeValue = before.value, let afterValue = after.value, beforeValue != afterValue {
            return true
        }
        if before.isEditable || after.isEditable { return true }
        if before.bundleIdentifier != nil, before.role == kAXWindowRole as String, before.value == nil {
            return true
        }
        if after.bundleIdentifier != nil, after.role == kAXWindowRole as String, after.value == nil {
            return true
        }
        return false
    }

    private func logSnapshot(_ label: String, _ snapshot: FocusedElementSnapshot?) {
        guard let snapshot else {
            InjectionLog.write("\(label)=nil")
            return
        }

        let valuePrefix = snapshot.value.map { String($0.prefix(30)) } ?? "nil"
        InjectionLog.write(
            "\(label)=bundle:\(snapshot.bundleIdentifier ?? "nil") role:\(snapshot.role ?? "nil") editable:\(snapshot.isEditable) hasFocus:\(snapshot.hasFocusedElement) value:\(valuePrefix)"
        )
    }

    private func isEditableRole(_ role: String?) -> Bool {
        guard let role else { return false }
        return [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField",
        ].contains(role)
    }

    private func isAttributeSettable(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, attribute, &settable)
        return status == .success && settable.boolValue
    }

    private func copyStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }
}

enum InjectionLog {
    private static var logURL: URL {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AwslVoiceInput", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("injection.log")
    }

    static func write(_ message: String) {
        let line = "\(Date()) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
            return
        }

        try? data.write(to: logURL)
    }
}
