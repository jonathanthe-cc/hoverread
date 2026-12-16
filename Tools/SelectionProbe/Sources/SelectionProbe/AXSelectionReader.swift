import AppKit
import ApplicationServices

/// Reads the selected text under a screen point through the macOS Accessibility API.
final class AXSelectionReader {
    private let systemWide = AXUIElementCreateSystemWide()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init() {
        // Never let a slow or hung app block us for long.
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
    }

    /// `point` uses AX coordinates: top-left origin of the primary screen.
    func read(at point: CGPoint) -> ProbeResult {
        let start = CFAbsoluteTimeGetCurrent()
        var result = ProbeResult()

        var hit: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        guard err == .success, let element = hit else {
            result.note = "No AX element at pointer (\(err.rawValue))"
            result.elapsedMs = ms(since: start)
            return result
        }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        result.pid = pid
        if pid == ownPID {
            result.note = "Pointer is over SelectionProbe itself"
            result.elapsedMs = ms(since: start)
            return result
        }
        let app = NSRunningApplication(processIdentifier: pid)
        result.appName = app?.localizedName ?? "pid \(pid)"
        result.bundleID = app?.bundleIdentifier ?? "?"
        result.role = string(element, kAXRoleAttribute) ?? "?"

        if isSecure(element) {
            result.secure = true
            result.note = "Secure text field: ignored on purpose"
            result.elapsedMs = ms(since: start)
            return result
        }

        // 1. The element under the pointer and its ancestors.
        var current: AXUIElement? = element
        for _ in 0..<12 {
            guard let el = current else { break }
            if let sel = selection(in: el) {
                apply(sel, to: &result)
                break
            }
            current = axElement(el, kAXParentAttribute)
        }

        // 2. The app's focused element (selection may live there even if the hit element is a child).
        if !result.found {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)
            if let focused = axElement(appElement, kAXFocusedUIElementAttribute) {
                if isSecure(focused) {
                    result.secure = true
                    result.note = "Focused field is secure: ignored on purpose"
                } else if var sel = selection(in: focused) {
                    sel.method = .axFocused
                    apply(sel, to: &result)
                }
            }
        }

        if result.found, let b = result.bounds {
            result.pointerInside = b.insetBy(dx: -6, dy: -6).contains(point)
        }
        if !result.found && result.note == nil {
            result.note = "App exposes no selected text via AX"
        }
        result.elapsedMs = ms(since: start)
        return result
    }

    /// Asks Chromium/Electron apps to build their accessibility tree.
    func enableWebAccessibility(for app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        let manual = AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let chromeFamily: Set<String> = [
            "com.google.Chrome", "com.google.Chrome.canary", "org.chromium.Chromium",
            "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
            "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        ]
        if manual != .success, let id = app.bundleIdentifier, chromeFamily.contains(id) {
            AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    // MARK: - Selection lookup

    private struct Selection {
        var method: Method
        var text: String
        var bounds: CGRect?
        var role: String?
    }

    private func selection(in el: AXUIElement) -> Selection? {
        // Native text views, text fields, most Electron/Chromium editors.
        if let text = string(el, kAXSelectedTextAttribute), !text.isEmpty {
            var bounds: CGRect?
            if let range = copy(el, kAXSelectedTextRangeAttribute),
               CFGetTypeID(range) == AXValueGetTypeID(),
               let value = copyParam(el, kAXBoundsForRangeParameterizedAttribute, range) {
                bounds = rect(value)
            }
            return Selection(method: .axText, text: text, bounds: bounds, role: string(el, kAXRoleAttribute))
        }
        // WebKit and Chromium web areas describe selections with text markers.
        if let markers = copy(el, "AXSelectedTextMarkerRange"),
           let text = copyParam(el, "AXStringForTextMarkerRange", markers) as? String,
           !text.isEmpty {
            let bounds = copyParam(el, "AXBoundsForTextMarkerRange", markers).flatMap(rect)
            return Selection(method: .axTextMarker, text: text, bounds: bounds, role: string(el, kAXRoleAttribute))
        }
        return nil
    }

    private func apply(_ sel: Selection, to result: inout ProbeResult) {
        result.method = sel.method
        result.text = sel.text
        result.bounds = sel.bounds
        if let role = sel.role { result.role = role }
    }

    private func isSecure(_ el: AXUIElement) -> Bool {
        string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
    }

    // MARK: - AX helpers

    private func copy(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }

    private func copyParam(_ el: AXUIElement, _ name: String, _ param: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(el, name as CFString, param, &value) == .success ? value : nil
    }

    private func string(_ el: AXUIElement, _ name: String) -> String? {
        copy(el, name) as? String
    }

    private func axElement(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = copy(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private func rect(_ value: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &r), r.width > 0, r.height > 0 else { return nil }
        return r
    }

    private func ms(since start: CFAbsoluteTime) -> Double {
        (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
}
