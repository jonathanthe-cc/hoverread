import AppKit
import ApplicationServices
import HoverReadCore
import PDFKit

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
    /// What was captured when it isn't a highlight, e.g. "Page 2 of 3" or "Visible text".
    var label: String? = nil
    /// A longer note, e.g. what an article read left out ("Skipped navigation, comments, ads").
    var detail: String? = nil
    /// Where the text is on screen, for the reading marker. Nil when unknown (clipboard, PDF pages).
    var locator: TextLocator? = nil
    /// For web articles: the page's address, title and the section read (for review lessons).
    var url: String? = nil
    var pageTitle: String? = nil
    var section: String? = nil
    /// Set when this is a smart skim of a page: its passages, summary and counts.
    var skim: Skim.Result? = nil
    /// Set for a page or chapter of a PDF with chapters: the book and the chapter, for the mini player's contents.
    var book: BookPosition? = nil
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
        guard let (text, bounds, locator) = found, !text.isEmpty else { return .nothing }
        return capture(text, bounds: bounds, element: element, pid: pid, restoreTables: restoreTables, locator: locator)
    }

    /// The selection in the frontmost app's focused element, wherever the pointer is (for Select All).
    /// `articleOnWeb`: Select All in a web page (not in a text field) reads the page's article instead.
    func readFocused(restoreTables: Bool, articleOnWeb: Bool = false) -> Outcome {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ownPID else { return .nothing }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        guard let focused = axElement(app, kAXFocusedUIElementAttribute) else { return .nothing }
        if isSecure(focused) { return .secure }
        guard let (text, bounds, locator) = searchUp(from: focused), !text.isEmpty else { return .nothing }
        if articleOnWeb, !editableRoles.contains(string(focused, kAXRoleAttribute) ?? ""),
           let web = outermostWebArea(from: focused),
           case .selection(let article) = readArticle(web, pid: pid, sectionAt: nil) {
            return .selection(article)
        }
        return capture(text, bounds: bounds, element: focused, pid: pid, restoreTables: restoreTables, locator: locator)
    }

    private let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Table restoration is skipped for very long selections (e.g. Select All on a whole page),
    /// where matching every cell against the text would be slow.
    private let maxTableRestoreLength = 20_000

    private func capture(_ rawText: String, bounds: CGRect?, element: AXUIElement, pid: pid_t, restoreTables: Bool,
                         label: String? = nil, locator: TextLocator? = nil) -> Outcome {
        var text = rawText
        if restoreTables, text.count <= maxTableRestoreLength,
           let restored = restoreTableBreaks(in: text, hit: element, bounds: bounds) {
            text = restored
        }
        let running = NSRunningApplication(processIdentifier: pid)
        let window = axElement(element, kAXWindowAttribute)
        var sel = CapturedSelection(
            text: text,
            bounds: bounds,
            appName: running?.localizedName ?? "pid \(pid)",
            bundleID: running?.bundleIdentifier,
            pid: pid,
            windowTitle: window.flatMap { string($0, kAXTitleAttribute) },
            source: .accessibility,
            label: label,
            locator: locator)
        sel.url = pageURL(from: element, window: window)
        return .selection(sel)
    }

    /// The web page's address when the browser shares it (for notes): the web area's AXURL, else a
    /// window document that is a web link (Safari).
    private func pageURL(from element: AXUIElement, window: AXUIElement?) -> String? {
        if let web = string(element, kAXRoleAttribute) == "AXWebArea" ? element : outermostWebArea(from: element) {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(web, kAXURLAttribute as CFString, &value) == .success, let value,
               CFGetTypeID(value) == CFURLGetTypeID() {
                let url = value as! CFURL as URL
                if url.scheme == "http" || url.scheme == "https" { return url.absoluteString }
            }
        }
        if let doc = window.flatMap({ string($0, kAXDocumentAttribute) }), doc.hasPrefix("http") { return doc }
        return nil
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

    // MARK: - Page under the pointer (⌃⌥A)

    /// The page under the pointer, else the most visible page in the front window (PDFs:
    /// Preview exposes one AXPage per page). Documents without pages give their visible text.
    /// With `chapter`, a PDF with chapters (from its outline, or "Chapter 3" headings) gives the
    /// whole chapter holding that page instead; other documents give what `readPage` gives.
    func readPage(at point: CGPoint, fallbackPID: pid_t? = nil, chapter: Bool = false) -> Outcome {
        var hit: AXUIElement?
        var pid: pid_t = 0
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success, let h = hit {
            AXUIElementGetPid(h, &pid)
            if pid == ownPID { hit = nil }
        }
        if hit == nil {
            if let fallbackPID { pid = fallbackPID } else {
                guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID else { return .nothing }
                pid = front.processIdentifier
            }
        }

        // 1. A page element containing the pointer.
        if let h = hit, let page = ancestor(of: h, where: isPage) {
            return pageOutcome(page, pid: pid, chapter: chapter)
        }
        // 2. The most visible page in the front window (pointer elsewhere, e.g. over a margin).
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        let window = axElement(app, kAXFocusedWindowAttribute)
        if let window, let page = mostVisiblePage(in: window) {
            return pageOutcome(page, pid: pid, chapter: chapter)
        }
        // 3. A web page: its article, or just the section under the pointer.
        let webFromHit = hit.flatMap { outermostWebArea(from: $0) }
        if let web = webFromHit ?? window.flatMap({ largestWebArea(in: $0) }) {
            let overContent = webFromHit != nil && hit.map { ancestor(of: $0, where: isPageChrome) == nil } == true
            if case .selection(let sel) = readArticle(web, pid: pid, sectionAt: overContent ? point.y : nil) {
                return .selection(sel)
            }
        }
        // 4. The visible text of the text view or web page under the pointer.
        if let h = hit ?? window, let (text, frame, locator) = visibleText(near: h), !text.isEmpty {
            return capture(text, bounds: frame, element: h, pid: pid, restoreTables: false, label: "Visible text", locator: locator)
        }
        return .nothing
    }

    private func isPage(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute) ?? ""
        if role == "AXPage" { return true }
        if role == "AXLink" || role == "AXButton" { return false } // "Page 2" in a blog's pagination
        // Chromium's PDF viewer and some readers label page regions "Page 3".
        let label = (string(el, kAXDescriptionAttribute) ?? string(el, kAXTitleAttribute) ?? "").lowercased()
        return label.range(of: #"^page \d+"#, options: .regularExpression) != nil
    }

    private func pageOutcome(_ page: AXUIElement, pid: pid_t, chapter: Bool = false) -> Outcome {
        var label = "Page"
        var index: Int?
        if let parent = axElement(page, kAXParentAttribute) {
            let pages = elements(parent, kAXChildrenAttribute).filter(isPage)
            if let i = pages.firstIndex(where: { CFEqual($0, page) }) {
                index = i
                label = "Page \(i + 1) of \(pages.count)"
            }
        }
        // Preview's AX text for a page can come out in drawing order (words scrambled), while
        // PDFKit's text for the same page is in reading order. Use the file when the window names one.
        var text = ""
        var position: BookPosition?
        if let index, let window = axElement(page, kAXWindowAttribute),
           let doc = string(window, kAXDocumentAttribute), let url = URL(string: doc), url.isFileURL,
           url.pathExtension.lowercased() == "pdf" {
            if let book = PDFBook.open(url), let unit = book.unit(containingPage: index) {
                position = BookPosition(book: book, unit: unit)
                if chapter, case .selection(var sel) = capture(book.text(ofUnit: unit), bounds: nil, element: page, pid: pid,
                                                               restoreTables: false, label: book.label(ofUnit: unit)) {
                    sel.book = BookPosition(book: book, unit: unit, wholeUnit: true)
                    sel.pageTitle = book.title(ofUnit: unit)
                    return .selection(sel)
                }
            }
            if let pdf = PDFDocument(url: url), index < pdf.pageCount, let pageText = pdf.page(at: index)?.string {
                text = pageText
            }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = staticText(in: page) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothing }
        guard case .selection(var sel) = capture(text, bounds: frame(page), element: page, pid: pid, restoreTables: false, label: label)
        else { return .nothing }
        sel.book = position
        return .selection(sel)
    }

    private func mostVisiblePage(in window: AXUIElement) -> AXUIElement? {
        guard let windowFrame = frame(window) else { return nil }
        var best: (AXUIElement, CGFloat)?
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 400 {
            let el = queue.removeFirst()
            visited += 1
            if isPage(el) {
                if let f = frame(el) {
                    let overlap = f.intersection(windowFrame)
                    let area = overlap.isNull ? 0 : overlap.width * overlap.height
                    if area > (best?.1 ?? 0) { best = (el, area) }
                }
                continue // don't look inside pages
            }
            queue.append(contentsOf: elements(el, kAXChildrenAttribute))
        }
        return best?.0
    }

    /// Text views: the visible character range. Web pages: static text inside the visible area.
    private func visibleText(near start: AXUIElement) -> (String, CGRect?, TextLocator?)? {
        var current: AXUIElement? = start
        for _ in 0..<maxDepth {
            guard let el = current else { break }
            if let rangeValue = copy(el, kAXVisibleCharacterRangeAttribute),
               let text = copyParam(el, kAXStringForRangeParameterizedAttribute, rangeValue) as? String, !text.isEmpty {
                var range = CFRange()
                let base = CFGetTypeID(rangeValue) == AXValueGetTypeID() && AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) ? range.location : 0
                return (text, frame(el), TextLocator(.textRange(el, base: base, text: text), container: el))
            }
            if string(el, kAXRoleAttribute) == "AXWebArea" {
                let visible = visibleArea(of: el)
                var pieces: [(AXUIElement, String)] = []
                let text = staticText(in: el, within: visible, pieces: &pieces)
                return (text, visible, TextLocator(.pieces(pieces), container: el))
            }
            current = axElement(el, kAXParentAttribute)
        }
        return nil
    }

    /// A web area's frame clipped to its window, i.e. what is on screen.
    private func visibleArea(of el: AXUIElement) -> CGRect? {
        guard let f = frame(el) else { return nil }
        guard let window = axElement(el, kAXWindowAttribute), let w = frame(window) else { return f }
        let clipped = f.intersection(w)
        return clipped.isNull ? f : clipped
    }

    /// Static text under `root`, in reading order, optionally only what lies inside `area`.
    /// A new line starts when the next piece of text sits lower on screen.
    private func staticText(in root: AXUIElement, within area: CGRect? = nil) -> String {
        var ignored: [(AXUIElement, String)] = []
        return staticText(in: root, within: area, pieces: &ignored)
    }

    private func staticText(in root: AXUIElement, within area: CGRect?, pieces: inout [(AXUIElement, String)]) -> String {
        var out = ""
        var collected: [(AXUIElement, String)] = []
        var lastFrame: CGRect?
        var visited = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 40, visited < 6000 else { return }
            visited += 1
            let f = frame(el)
            if let area, let f, !f.intersects(area) { return } // skip what's scrolled out of view
            if string(el, kAXRoleAttribute) == (kAXStaticTextRole as String) {
                let piece = string(el, kAXValueAttribute) ?? ""
                guard !piece.isEmpty else { return }
                if !out.isEmpty {
                    if let f, let last = lastFrame, f.minY >= last.maxY - 2 { out += "\n" } else { out += " " }
                }
                out += piece
                collected.append((el, piece))
                if let f { lastFrame = f }
                return
            }
            for child in elements(el, kAXChildrenAttribute) { walk(child, depth + 1) }
        }
        walk(root, 0)
        pieces = collected
        return out
    }

    // MARK: - Articles (web pages)

    /// The article of a web page, or the section whose heading is above screen y `sectionAt`.
    func readArticle(_ webArea: AXUIElement, pid: pid_t, sectionAt y: CGFloat?) -> Outcome {
        var texts: [(AXUIElement, String)] = []
        let page = snapshot(webArea, texts: &texts)
        guard let article = ArticleExtractor.extract(page, sectionAt: y), article.words >= 20 else { return .nothing }
        let label = article.section.map { "Section · \($0)" } ?? "Article · \(article.words.formatted()) words"
        guard case .selection(var sel) = capture(article.text, bounds: visibleArea(of: webArea), element: webArea,
                                                  pid: pid, restoreTables: false, label: label) else { return .nothing }
        sel.detail = article.skippedSummary
        sel.pageTitle = article.title ?? sel.windowTitle
        sel.section = article.section
        var url: CFTypeRef?
        if AXUIElementCopyAttributeValue(webArea, kAXURLAttribute as CFString, &url) == .success, let url,
           CFGetTypeID(url) == CFURLGetTypeID() {
            sel.url = (url as! CFURL as URL).absoluteString
        }
        sel.locator = TextLocator(.pieces(article.sourceRefs.filter { texts.indices.contains($0) }.map { texts[$0] }), container: webArea)
        return .selection(sel)
    }

    /// The whole article of the web page in the front app's focused window.
    func readFrontArticle() -> Outcome {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID else { return .nothing }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.6)
        guard let window = axElement(app, kAXFocusedWindowAttribute), let web = largestWebArea(in: window) else { return .nothing }
        return readArticle(web, pid: front.processIdentifier, sectionAt: nil)
    }

    var debugNote = ""

    func readArticleForTesting(pid: pid_t, sectionAt y: CGFloat?) -> Outcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 1.5) // Chromium builds its tree after the switch
        let windows = elements(app, kAXWindowsAttribute)
        guard let web = windows.lazy.compactMap({ self.largestWebArea(in: $0) }).first else {
            debugNote = "windows: \(windows.count), no web area"; return .nothing
        }
        let page = snapshot(web)
        func count(_ n: WebNode) -> Int { 1 + n.children.reduce(0) { $0 + count($1) } }
        let root = ArticleExtractor.chooseRoot(page)
        func headings(_ n: WebNode) -> [String] {
            (n.role == "AXHeading" ? ["\(n.title.prefix(24))@\(n.frame.map { "\(Int($0.minY))" } ?? "nil")"] : []) + n.children.flatMap(headings)
        }
        debugNote = headings(root).joined(separator: " | ") + "\n"
        debugNote += "nodes: \(count(page)), page text: \(page.textLength), root: \(root.role)/\(root.subrole) text \(root.textLength), words: \(ArticleExtractor.extract(page)?.words ?? -1)"
        return readArticle(web, pid: pid, sectionAt: y)
    }

    /// The top page's web area (a hit inside an iframe belongs to the page around it).
    private func outermostWebArea(from start: AXUIElement) -> AXUIElement? {
        var found: AXUIElement?
        var current: AXUIElement? = start
        for _ in 0..<maxDepth {
            guard let el = current else { break }
            let role = string(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" { found = el }
            if role == (kAXWindowRole as String) { break }
            current = axElement(el, kAXParentAttribute)
        }
        return found
    }

    private func largestWebArea(in window: AXUIElement) -> AXUIElement? {
        var best: (AXUIElement, CGFloat)?
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let el = queue.removeFirst()
            visited += 1
            if string(el, kAXRoleAttribute) == "AXWebArea" {
                let area = frame(el).map { $0.width * $0.height } ?? 0
                if area > (best?.1 ?? -1) { best = (el, area) }
                continue
            }
            queue.append(contentsOf: elements(el, kAXChildrenAttribute))
        }
        return best?.0
    }

    /// Navigation, sidebars, site header and footer: the pointer there means "the whole article".
    private func isPageChrome(_ el: AXUIElement) -> Bool {
        ["AXLandmarkNavigation", "AXLandmarkComplementary", "AXLandmarkBanner", "AXLandmarkContentInfo"]
            .contains(string(el, kAXSubroleAttribute) ?? "")
    }

    private static let snapshotAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, "AXDOMIdentifier", "AXDOMClassList",
        kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXFrame", kAXChildrenAttribute,
    ] as CFArray

    /// Copies the page's tree, one IPC call per node. Navigation, sidebars, embedded frames and
    /// controls are cut off without visiting their insides. Bounded by node count and time.
    func snapshot(_ webArea: AXUIElement, nodeLimit: Int = 30_000, seconds: TimeInterval = 4) -> WebNode {
        var ignored: [(AXUIElement, String)] = []
        return snapshot(webArea, texts: &ignored, nodeLimit: nodeLimit, seconds: seconds)
    }

    /// `texts` receives every static text element copied; `WebNode.ref` indexes into it.
    func snapshot(_ webArea: AXUIElement, texts: inout [(AXUIElement, String)], nodeLimit: Int = 30_000,
                  seconds: TimeInterval = 4) -> WebNode {
        var collected: [(AXUIElement, String)] = []
        defer { texts = collected }
        let deadline = Date().addingTimeInterval(seconds)
        var count = 0
        func node(_ el: AXUIElement, depth: Int, inside: Bool, isRoot: Bool) -> WebNode? {
            guard count < nodeLimit, depth < 150, Date() < deadline else { return nil }
            count += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, Self.snapshotAttributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 10 else { return nil }
            func text(_ i: Int) -> String { values[i] as? String ?? "" }
            var n = WebNode(role: text(0), subrole: text(1), roleDescription: text(2), domID: text(3),
                            classes: values[4] as? [String] ?? [], title: text(5), label: text(6))
            if let s = values[7] as? String { n.value = s } else if let level = values[7] as? NSNumber { n.level = level.intValue }
            n.frame = rect(values[8])
            if !isRoot, n.role == "AXWebArea" { return .skipped(.embeds) }
            if let reason = WebBoilerplate.structural(n, insideContent: inside) { return .skipped(reason) }
            if n.role == "AXStaticText" {
                n.ref = collected.count
                collected.append((el, n.value))
                return n
            }
            if n.role == "AXImage" { return n }
            if WebBoilerplate.controlRoles.contains(n.role), !(n.role == "AXButton" && n.roleDescription == "disclosure triangle"),
               n.role != "AXDisclosureTriangle" { return n }
            if n.role == "AXTable" { n.hasColumnHeaders = !elements(el, "AXColumnHeaderUIElements").isEmpty }
            let childrenInside = inside || n.subrole == "AXLandmarkMain" || n.subrole == "AXDocumentArticle"
            let children = (values[9] as? [AnyObject] ?? []).compactMap {
                CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
            }
            n.children = children.compactMap { node($0, depth: depth + 1, inside: childrenInside, isRoot: false) }
            return n
        }
        return node(webArea, depth: 0, inside: false, isRoot: true) ?? WebNode(role: "AXWebArea")
    }

    private func ancestor(of start: AXUIElement, where test: (AXUIElement) -> Bool) -> AXUIElement? {
        var current: AXUIElement? = start
        for _ in 0..<maxDepth {
            guard let el = current else { return nil }
            if test(el) { return el }
            current = axElement(el, kAXParentAttribute)
        }
        return nil
    }

    private func frame(_ el: AXUIElement) -> CGRect? {
        copy(el, "AXFrame").flatMap(rect)
    }

    // MARK: - Selection lookup

    private func searchUp(from start: AXUIElement) -> (String, CGRect?, TextLocator?)? {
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

    /// The selected text in `el`, its bounds, and how to find parts of it on screen later.
    private func selection(in el: AXUIElement) -> (String, CGRect?, TextLocator?)? {
        if let text = string(el, kAXSelectedTextAttribute), !text.isEmpty {
            let isWebArea = string(el, kAXRoleAttribute) == "AXWebArea"
            var bounds: CGRect?
            var locator: TextLocator?
            if let range = copy(el, kAXSelectedTextRangeAttribute), CFGetTypeID(range) == AXValueGetTypeID() {
                if let value = copyParam(el, kAXBoundsForRangeParameterizedAttribute, range) { bounds = rect(value) }
                var r = CFRange()
                if !isWebArea, AXValueGetValue(range as! AXValue, .cfRange, &r) {
                    locator = TextLocator(.textRange(el, base: r.location, text: text), container: el)
                }
            }
            if isWebArea, let bounds { locator = TextLocator(.webSelection(webArea: el, bounds: bounds), container: el) }
            return (text, bounds, locator)
        }
        if let markers = copy(el, "AXSelectedTextMarkerRange"),
           let text = copyParam(el, "AXStringForTextMarkerRange", markers) as? String, !text.isEmpty {
            let bounds = copyParam(el, "AXBoundsForTextMarkerRange", markers).flatMap(rect)
            // Web selections: the page's text nodes under the selection, collected when reading starts.
            let locator = bounds.map { TextLocator(.webSelection(webArea: el, bounds: $0), container: el) }
            return (text, bounds, locator)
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
