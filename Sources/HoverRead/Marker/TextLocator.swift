import AppKit
import ApplicationServices

/// Where a captured text lives on screen, so the reading marker can point at the part being read.
/// Ranges are UTF-16 offsets into `alignText`, the text the spoken sentences are matched against.
final class TextLocator: @unchecked Sendable {
    enum Source {
        /// A native text view: the selection started at `base` in `element`'s text.
        case textRange(AXUIElement, base: Int, text: String)
        /// Web text whose static text elements are known (articles, visible text).
        case pieces([(AXUIElement, String)])
        /// A web selection: its static text elements are collected on first use (it walks the page).
        case webSelection(webArea: AXUIElement, bounds: CGRect)
    }

    let source: Source
    /// The page or text view, for what is currently on screen.
    let container: AXUIElement
    /// Whether the marker may scroll the page to keep up (web content only).
    var canScroll: Bool { if case .textRange = source { return false }; return true }

    private(set) var alignText = ""
    private var pieceRanges: [(element: AXUIElement, range: Range<Int>)] = []
    private var prepared = false
    private let lock = NSLock()

    init(_ source: Source, container: AXUIElement) {
        self.source = source
        self.container = container
    }

    /// Builds the text to align against. Can take a moment for web selections; call off the main thread.
    func prepare() {
        lock.lock(); defer { lock.unlock() }
        guard !prepared else { return }
        prepared = true
        switch source {
        case .textRange(_, _, let text):
            alignText = text
        case .pieces(let pieces):
            setPieces(pieces)
        case .webSelection(let webArea, let bounds):
            setPieces(Self.staticTexts(in: webArea, intersecting: bounds.insetBy(dx: -2, dy: -2)))
        }
    }

    private func setPieces(_ pieces: [(AXUIElement, String)]) {
        var text = ""
        var ranges: [(AXUIElement, Range<Int>)] = []
        for (element, value) in pieces {
            if !text.isEmpty { text += " " }
            let start = text.utf16.count
            text += value
            ranges.append((element, start..<text.utf16.count))
        }
        alignText = text
        pieceRanges = ranges
    }

    /// Screen rectangles (AX coordinates), one per line, covering `range`.
    func rects(for range: Range<Int>) -> [CGRect] {
        switch source {
        case .textRange(let element, let base, _):
            return Self.lineRects(element, CFRange(location: base + range.lowerBound, length: range.count))
        case .pieces, .webSelection:
            var out: [CGRect] = []
            for piece in pieceRanges where piece.range.overlaps(range) {
                let lo = max(range.lowerBound, piece.range.lowerBound) - piece.range.lowerBound
                let hi = min(range.upperBound, piece.range.upperBound) - piece.range.lowerBound
                let lines = Self.lineRects(piece.element, CFRange(location: lo, length: hi - lo))
                // Some nodes (WebKit's stitched text) answer with a caret: use the whole node then.
                out += lines.isEmpty ? (Self.frame(piece.element).map { [$0] } ?? []) : lines
            }
            return Self.mergeLines(out)
        }
    }

    /// What of the container is on screen: its frame clipped to its window.
    func visibleFrame() -> CGRect? {
        guard let f = Self.frame(container) else { return nil }
        guard let window = Self.element(container, kAXWindowAttribute), let w = Self.frame(window) else { return f }
        let clipped = f.intersection(w)
        return clipped.isNull ? nil : clipped
    }

    /// Whether the page or text view this text came from is what its app shows right now: the app
    /// is in front, the text's window is its focused window, and the middle of the text's visible
    /// area hit-tests into it (another browser tab in the same window doesn't).
    func isShowing() -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(container, &pid) == .success,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(container, kAXRoleAttribute as CFString, &role) == .invalidUIElement { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if let window = Self.element(container, kAXWindowAttribute), let focused = Self.element(app, kAXFocusedWindowAttribute),
           !CFEqual(window, focused) { return false }
        guard let visible = visibleFrame(), visible.width > 4, visible.height > 4 else { return false }
        // Hit-test the app itself, not the system: our own marker window may be over that point.
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(visible.midX), Float(visible.midY), &hit) == .success,
              var el = hit else { return true } // can't tell: keep showing
        for _ in 0..<120 {
            if CFEqual(el, container) { return true }
            guard let parent = Self.element(el, kAXParentAttribute) else { return false }
            el = parent
        }
        return false
    }

    /// Scrolls the page so the start of `range` is in view.
    func reveal(_ range: Range<Int>) {
        guard canScroll, let piece = pieceRanges.first(where: { $0.range.overlaps(range) }) else { return }
        AXUIElementPerformAction(piece.element, "AXScrollToVisible" as CFString)
    }

    // MARK: - Geometry

    /// Bounds of a text range split into lines: Accessibility returns one box around all of it,
    /// so for several lines the first and last characters give the ragged ends.
    static func lineRects(_ el: AXUIElement, _ range: CFRange) -> [CGRect] {
        guard range.length > 0, let all = bounds(el, range), all.width >= 3, all.height >= 3 else { return [] }
        guard let first = bounds(el, CFRange(location: range.location, length: 1)),
              let last = bounds(el, CFRange(location: range.location + range.length - 1, length: 1)),
              first.height > 2, all.height > first.height * 1.6 else { return [all] }
        var rects = [CGRect(x: first.minX, y: first.minY, width: max(2, all.maxX - first.minX), height: first.height)]
        if last.minY - first.maxY > 2 {
            rects.append(CGRect(x: all.minX, y: first.maxY, width: all.width, height: last.minY - first.maxY))
        }
        rects.append(CGRect(x: all.minX, y: last.minY, width: max(2, last.maxX - all.minX), height: last.height))
        return rects
    }

    /// Joins boxes on the same line (inline links and code split a line into several nodes).
    static func mergeLines(_ rects: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for r in rects {
            if let i = out.lastIndex(where: { abs($0.midY - r.midY) < min($0.height, r.height) / 2 && r.minX - $0.maxX < 24 }) {
                out[i] = out[i].union(r)
            } else {
                out.append(r)
            }
        }
        return out
    }

    private static func bounds(_ el: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let param = AXValueCreate(.cfRange, &r) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, param, &value) == .success,
              let value else { return nil }
        return rect(value)
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, "AXFrame" as CFString, &value) == .success, let value else { return nil }
        return rect(value)
    }

    private static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func rect(_ value: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &r), r.width > 0, r.height > 0 else { return nil }
        return r
    }

    /// Static text under `root` whose frame meets `area`, in document order.
    static func staticTexts(in root: AXUIElement, intersecting area: CGRect) -> [(AXUIElement, String)] {
        var out: [(AXUIElement, String)] = []
        var visited = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 60, visited < 8000 else { return }
            visited += 1
            var values: CFArray?
            let names = [kAXRoleAttribute, "AXFrame", kAXValueAttribute, kAXChildrenAttribute] as CFArray
            guard AXUIElementCopyMultipleAttributeValues(el, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let v = values as? [AnyObject], v.count == 4 else { return }
            if let f = rect(v[1]), !f.intersects(area) { return }
            if v[0] as? String == "AXStaticText" {
                if let s = v[2] as? String, !s.isEmpty { out.append((el, s)) }
                return
            }
            for child in (v[3] as? [AnyObject] ?? []) where CFGetTypeID(child) == AXUIElementGetTypeID() {
                walk(child as! AXUIElement, depth + 1)
            }
        }
        walk(root, 0)
        return out
    }
}
