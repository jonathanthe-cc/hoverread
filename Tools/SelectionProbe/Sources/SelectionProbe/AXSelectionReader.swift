import AppKit
import ApplicationServices

/// Reads the selected text under a screen point through the macOS Accessibility API.
final class AXSelectionReader {
    private let systemWide = AXUIElementCreateSystemWide()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// How far up the tree to look. Web pages (e.g. tables in chat apps) nest very deeply.
    private let maxDepth = 80
    /// Trace lines for the current read: roles and error codes only, never text.
    private var trace: [String] = []

    init() {
        // Chromium and PDF views may build their AX tree on first request; allow time for that.
        AXUIElementSetMessagingTimeout(systemWide, 0.6)
    }

    /// `point` uses AX coordinates: top-left origin of the primary screen.
    func read(at point: CGPoint, restoreTables: Bool = true) -> ProbeResult {
        self.restoreTables = restoreTables
        trace = []
        var result = readSelection(at: point)
        result.diagnostics = trace
        return result
    }

    private func readSelection(at point: CGPoint) -> ProbeResult {
        let start = CFAbsoluteTimeGetCurrent()
        var result = ProbeResult()

        var hit: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        guard err == .success, let element = hit else {
            result.note = "No AX element at pointer (\(axErrorName(err)))"
            trace.append("hit-test failed: \(axErrorName(err))")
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

        trace.append("app \(result.bundleID)")

        // 1. The element under the pointer and its ancestors.
        trace.append("— from pointer:")
        if let sel = searchUp(from: element) {
            apply(sel, to: &result)
        }

        // 2. The app's focused element and its ancestors (selection may live there).
        if !result.found {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.6)
            trace.append("— from focused element:")
            if let focused = axElement(appElement, kAXFocusedUIElementAttribute) {
                if isSecure(focused) {
                    result.secure = true
                    result.note = "Focused field is secure: ignored on purpose"
                } else if var sel = searchUp(from: focused) {
                    sel.method = .axFocused
                    apply(sel, to: &result)
                }
            } else {
                trace.append("no focused element (\(lastError))")
            }
        }

        if restoreTables, result.found, let text = result.text {
            restoreTableBreaks(in: text, hit: element, bounds: result.bounds, result: &result)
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

    // MARK: - Tables

    private let tableRoles: Set<String> = ["AXTable", "AXGrid"]
    private var restoreTables = true

    /// If the selection touches table(s), put tabs between cells and newlines between rows.
    private func restoreTableBreaks(in text: String, hit: AXUIElement, bounds: CGRect?, result: inout ProbeResult) {
        let start = CFAbsoluteTimeGetCurrent()
        let tables = findTables(near: hit, selectionBounds: bounds)
        guard !tables.isEmpty else { return }

        var cells: [TableCell] = []
        var rowID = 0
        for table in tables {
            let rows = elements(table, kAXRowsAttribute).nilIfEmpty
                ?? elements(table, kAXChildrenAttribute).filter { string($0, kAXRoleAttribute) == (kAXRowRole as String) }
            for row in rows {
                for cell in elements(row, kAXChildrenAttribute) where cells.count < 3000 {
                    cells.append(TableCell(text: visibleText(of: cell, depth: 0), row: rowID))
                }
                rowID += 1
            }
        }

        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        if let restored = TableBreaks.insert(into: text, cells: cells) {
            result.text = restored.text
            result.tableNote = "\(restored.rows) rows, \(restored.cells) cells"
            trace.append(String(format: "table: %d table(s), %d cells read; matched %d rows × %d cells in %.0f ms",
                                tables.count, cells.count, restored.rows, restored.cells, ms))
        } else {
            trace.append(String(format: "table: %d table(s), %d cells read, but none matched the selection (%.0f ms)",
                                tables.count, cells.count, ms))
        }
    }

    /// Tables that contain the pointer, plus tables on the page that overlap the selection.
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

        // Breadth-first search, skipping subtrees that lie outside the selection's rectangle.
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

        // Document order: top to bottom, then left to right.
        return tables.sorted {
            let a = copy($0, "AXFrame").flatMap(rect) ?? .zero
            let b = copy($1, "AXFrame").flatMap(rect) ?? .zero
            return a.minY != b.minY ? a.minY < b.minY : a.minX < b.minX
        }
    }

    /// The text a cell shows: its static-text descendants joined together.
    private func visibleText(of el: AXUIElement, depth: Int) -> String {
        let role = string(el, kAXRoleAttribute) ?? ""
        if role == (kAXStaticTextRole as String) { return string(el, kAXValueAttribute) ?? "" }
        guard depth < 8 else { return "" }
        let children = elements(el, kAXChildrenAttribute)
        if children.isEmpty { return string(el, kAXValueAttribute) ?? string(el, kAXTitleAttribute) ?? "" }
        return children.map { visibleText(of: $0, depth: depth + 1) }.joined(separator: " ")
    }

    private func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let v = copy(el, name), CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    // MARK: - Selection lookup

    private struct Selection {
        var method: Method
        var text: String
        var bounds: CGRect?
        var role: String?
    }

    /// Walks from `start` to the window, checking each element for a selection.
    /// Stops at the first web area, since its text-marker selection covers the whole page.
    private func searchUp(from start: AXUIElement) -> Selection? {
        var current: AXUIElement? = start
        var depth = 0
        while let el = current, depth < maxDepth {
            let role = string(el, kAXRoleAttribute) ?? "?"
            if let sel = selection(in: el) {
                trace.append("  [\(depth)] \(role) → found via \(sel.method.rawValue), \(sel.text.count) chars, position \(sel.bounds == nil ? "missing" : "ok")")
                return sel
            }
            trace.append("  [\(depth)] \(role): \(selectionAttributeSummary(el))")
            if role == "AXWebArea" || role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) { break }
            current = axElement(el, kAXParentAttribute)
            depth += 1
        }
        if depth >= maxDepth { trace.append("  stopped: deeper than \(maxDepth) levels") }
        return nil
    }

    /// Why an element gave no selection, as error names. Collapsed to keep the log short.
    private func selectionAttributeSummary(_ el: AXUIElement) -> String {
        var v: CFTypeRef?
        let textErr = AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &v)
        let textState = textErr == .success ? "empty" : axErrorName(textErr)
        let markerErr = AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &v)
        var markerState = markerErr == .success ? "present" : axErrorName(markerErr)
        if markerErr == .success, let m = v {
            var s: CFTypeRef?
            let strErr = AXUIElementCopyParameterizedAttributeValue(el, "AXStringForTextMarkerRange" as CFString, m, &s)
            markerState += strErr == .success ? " (string: \((s as? String)?.count ?? 0) chars)" : " (string: \(axErrorName(strErr)))"
        }
        return "selectedText \(textState), marker \(markerState)"
    }

    private var lastError = "?"

    private func axErrorName(_ e: AXError) -> String {
        switch e {
        case .success: return "ok"
        case .attributeUnsupported: return "unsupported"
        case .noValue: return "no value"
        case .cannotComplete: return "timeout/cannot complete"
        case .notImplemented: return "not implemented"
        case .apiDisabled: return "AX disabled"
        case .invalidUIElement: return "invalid element"
        case .parameterizedAttributeUnsupported: return "param unsupported"
        case .illegalArgument: return "illegal argument"
        case .failure: return "failure"
        default: return "error \(e.rawValue)"
        }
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
        let err = AXUIElementCopyAttributeValue(el, name as CFString, &value)
        if err != .success { lastError = axErrorName(err) }
        return err == .success ? value : nil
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
