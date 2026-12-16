import AppKit
import ApplicationServices
import HoverReadCore

struct CapturedSelection {
    enum Source { case accessibility, clipboard }

    var text: String
    /// Selection rectangle in AX coordinates (top-left origin of the primary screen), if the app reports it.
    var bounds: CGRect?
    var appName: String
    var bundleID: String?
    var pid: pid_t
    var windowTitle: String?
    var source: Source
}

/// Reads the selected text under a screen point through the Accessibility API.
/// Findings from SelectionProbe: walk up to the web area (deep pages), retry later for
/// lazy apps (caller's job), restore table cell/row breaks, skip secure fields.
final class SelectionReader {
    enum Outcome {
        case selection(CapturedSelection)
        case secure
        case nothing
    }

    private let systemWide = AXUIElementCreateSystemWide()
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let maxDepth = 80
    private let tableRoles: Set<String> = ["AXTable", "AXGrid"]

    init() {
        AXUIElementSetMessagingTimeout(systemWide, 0.6)
    }

    /// `point` is in AX coordinates. Table restoration walks the page, so skip it on frequent hover reads.
    func read(at point: CGPoint, restoreTables: Bool) -> Outcome {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              let element = hit else { return .nothing }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != ownPID else { return .nothing }
        if isSecure(element) { return .secure }

        var found = searchUp(from: element)
        if found == nil {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.6)
            if let focused = axElement(app, kAXFocusedUIElementAttribute) {
                if isSecure(focused) { return .secure }
                found = searchUp(from: focused)
            }
        }
        guard let (text, bounds) = found, !text.isEmpty else { return .nothing }
        return capture(text, bounds: bounds, element: element, pid: pid, restoreTables: restoreTables)
    }

    /// The selection in the frontmost app's focused element, wherever the pointer is (for Select All).
    func readFocused(restoreTables: Bool) -> Outcome {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ownPID else { return .nothing }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        guard let focused = axElement(app, kAXFocusedUIElementAttribute) else { return .nothing }
        if isSecure(focused) { return .secure }
        guard let (text, bounds) = searchUp(from: focused), !text.isEmpty else { return .nothing }
        return capture(text, bounds: bounds, element: focused, pid: pid, restoreTables: restoreTables)
    }

    /// Table restoration is skipped for very long selections (e.g. Select All on a whole page),
    /// where matching every cell against the text would be slow.
    private let maxTableRestoreLength = 20_000

    private func capture(_ rawText: String, bounds: CGRect?, element: AXUIElement, pid: pid_t, restoreTables: Bool) -> Outcome {
        var text = rawText
        if restoreTables, text.count <= maxTableRestoreLength,
           let restored = restoreTableBreaks(in: text, hit: element, bounds: bounds) {
            text = restored
        }
        let running = NSRunningApplication(processIdentifier: pid)
        let window = axElement(element, kAXWindowAttribute)
        return .selection(CapturedSelection(
            text: text,
            bounds: bounds,
            appName: running?.localizedName ?? "pid \(pid)",
            bundleID: running?.bundleIdentifier,
            pid: pid,
            windowTitle: window.flatMap { string($0, kAXTitleAttribute) },
            source: .accessibility))
    }

    /// Asks Chromium/Electron apps (Chrome, Helium, VS Code, Slack…) to build their accessibility tree.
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

    private func searchUp(from start: AXUIElement) -> (String, CGRect?)? {
        var current: AXUIElement? = start
        var depth = 0
        while let el = current, depth < maxDepth {
            if let sel = selection(in: el) { return sel }
            let role = string(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" || role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) { break }
            current = axElement(el, kAXParentAttribute)
            depth += 1
        }
        return nil
    }

    private func selection(in el: AXUIElement) -> (String, CGRect?)? {
        if let text = string(el, kAXSelectedTextAttribute), !text.isEmpty {
            var bounds: CGRect?
            if let range = copy(el, kAXSelectedTextRangeAttribute), CFGetTypeID(range) == AXValueGetTypeID(),
               let value = copyParam(el, kAXBoundsForRangeParameterizedAttribute, range) {
                bounds = rect(value)
            }
            return (text, bounds)
        }
        if let markers = copy(el, "AXSelectedTextMarkerRange"),
           let text = copyParam(el, "AXStringForTextMarkerRange", markers) as? String, !text.isEmpty {
            return (text, copyParam(el, "AXBoundsForTextMarkerRange", markers).flatMap(rect))
        }
        return nil
    }

    private func isSecure(_ el: AXUIElement) -> Bool {
        string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
    }

    // MARK: - Tables

    private func restoreTableBreaks(in text: String, hit: AXUIElement, bounds: CGRect?) -> String? {
        let tables = findTables(near: hit, selectionBounds: bounds)
        guard !tables.isEmpty else { return nil }
        var cells: [TableCell] = []
        var rowID = 0
        for table in tables {
            var rows = elements(table, kAXRowsAttribute)
            if rows.isEmpty {
                rows = elements(table, kAXChildrenAttribute).filter { string($0, kAXRoleAttribute) == (kAXRowRole as String) }
            }
            for row in rows {
                for cell in elements(row, kAXChildrenAttribute) where cells.count < 3000 {
                    cells.append(TableCell(text: visibleText(of: cell, depth: 0), row: rowID))
                }
                rowID += 1
            }
        }
        return TableBreaks.insert(into: text, cells: cells)?.text
    }

    private func findTables(near hit: AXUIElement, selectionBounds: CGRect?) -> [AXUIElement] {
        var tables: [AXUIElement] = []
        var webArea: AXUIElement?
        var current: AXUIElement? = hit
        for _ in 0..<maxDepth {
            guard let el = current else { break }
            let role = string(el, kAXRoleAttribute) ?? ""
            if tableRoles.contains(role) { tables.append(el) }
            if role == "AXWebArea" { webArea = el; break }
            current = axElement(el, kAXParentAttribute)
        }
        if let webArea, let area = selectionBounds?.insetBy(dx: -4, dy: -4) {
            var queue = elements(webArea, kAXChildrenAttribute)
            var visited = 0
            while !queue.isEmpty, visited < 1500 {
                let el = queue.removeFirst()
                visited += 1
                if let frame = copy(el, "AXFrame").flatMap(rect), !frame.intersects(area) { continue }
                if tableRoles.contains(string(el, kAXRoleAttribute) ?? "") {
                    if !tables.contains(where: { CFEqual($0, el) }) { tables.append(el) }
                    continue
                }
                queue.append(contentsOf: elements(el, kAXChildrenAttribute))
            }
        }
        return tables.sorted {
            let a = copy($0, "AXFrame").flatMap(rect) ?? .zero
            let b = copy($1, "AXFrame").flatMap(rect) ?? .zero
            return a.minY != b.minY ? a.minY < b.minY : a.minX < b.minX
        }
    }

    private func visibleText(of el: AXUIElement, depth: Int) -> String {
        let role = string(el, kAXRoleAttribute) ?? ""
        if role == (kAXStaticTextRole as String) { return string(el, kAXValueAttribute) ?? "" }
        guard depth < 8 else { return "" }
        let children = elements(el, kAXChildrenAttribute)
        if children.isEmpty { return string(el, kAXValueAttribute) ?? string(el, kAXTitleAttribute) ?? "" }
        return children.map { visibleText(of: $0, depth: depth + 1) }.joined(separator: " ")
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

    private func string(_ el: AXUIElement, _ name: String) -> String? { copy(el, name) as? String }

    private func axElement(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = copy(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let v = copy(el, name), CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    private func rect(_ value: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &r), r.width > 0, r.height > 0 else { return nil }
        return r
    }
}
