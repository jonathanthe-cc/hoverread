import Foundation
import CoreGraphics

/// One node of a web page's accessibility tree, copied out so extraction is pure and testable.
/// Frames are in screen coordinates with a top-left origin, as the Accessibility API reports them.
public struct WebNode: Sendable {
    public var role: String
    public var subrole: String
    public var roleDescription: String
    public var domID: String
    public var classes: [String]
    public var title: String
    public var label: String
    public var value: String
    /// Heading level (AXValue of an AXHeading).
    public var level: Int
    public var frame: CGRect?
    public var hasColumnHeaders: Bool
    public var children: [WebNode]
    /// For static text: an index into the caller's list of live elements, so the reading
    /// marker can find the text on screen later. -1 when not tracked.
    public var ref: Int = -1

    public init(role: String, subrole: String = "", roleDescription: String = "", domID: String = "",
                classes: [String] = [], title: String = "", label: String = "", value: String = "",
                level: Int = 0, frame: CGRect? = nil, hasColumnHeaders: Bool = false, children: [WebNode] = []) {
        self.role = role; self.subrole = subrole; self.roleDescription = roleDescription
        self.domID = domID; self.classes = classes; self.title = title; self.label = label
        self.value = value; self.level = level; self.frame = frame
        self.hasColumnHeaders = hasColumnHeaders; self.children = children
    }

    /// A placeholder for a subtree the snapshot left out on purpose (`subrole` holds the reason).
    public static func skipped(_ reason: SkipReason) -> WebNode {
        WebNode(role: skippedRole, subrole: reason.rawValue)
    }
    public static let skippedRole = "HRSkipped"

    /// Length of all static text below this node.
    public var textLength: Int {
        role == "AXStaticText" ? value.count : children.reduce(0) { $0 + $1.textLength }
    }

    func contains(where test: (WebNode) -> Bool) -> Bool {
        test(self) || children.contains { $0.contains(where: test) }
    }
}

/// Why part of a page was left out of the article.
public enum SkipReason: String, CaseIterable, Sendable {
    case navigation, header, footer, sidebar, comments, ads, related, share, newsletter, cookies, popups, toc, embeds, forms, linkLists, extras

    public var label: String {
        switch self {
        case .navigation: return "navigation"
        case .header: return "site header"
        case .footer: return "footer"
        case .sidebar: return "sidebar"
        case .comments: return "comments"
        case .ads: return "ads"
        case .related: return "related posts"
        case .share: return "share buttons"
        case .newsletter: return "sign-up boxes"
        case .cookies: return "cookie notice"
        case .popups: return "pop-ups"
        case .toc: return "table of contents"
        case .embeds: return "embedded frames"
        case .forms: return "forms"
        case .linkLists: return "link lists"
        case .extras: return "page extras (tags, data previews, widgets)"
        }
    }

    /// Class-name matches that are certain enough to drop even a large subtree (comments can outweigh a post).
    var isStrong: Bool { [.comments, .ads, .share, .newsletter, .cookies, .popups].contains(self) }
}

/// Rules for what on a web page is not the article.
public enum WebBoilerplate {
    static let landmarks: [String: SkipReason] = [
        "AXLandmarkNavigation": .navigation, "AXLandmarkSearch": .navigation,
        "AXLandmarkBanner": .header, "AXLandmarkContentInfo": .footer, "AXLandmarkComplementary": .sidebar,
    ]

    /// Interactive elements carry no reading text.
    public static let controlRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXComboBox", "AXSlider", "AXMenuButton", "AXIncrementor", "AXTabGroup", "AXToolbar",
        "AXMenuBar", "AXMenu", "AXDisclosureTriangle", "AXSearchField", "AXColorWell", "AXDateField",
    ]

    /// Inline elements that never start a new paragraph.
    static let inlineSubroles: Set<String> = [
        "AXCodeStyleGroup", "AXStrongStyleGroup", "AXEmphasisStyleGroup", "AXTimeGroup",
        "AXSubscriptStyleGroup", "AXSuperscriptStyleGroup", "AXInsertStyleGroup", "AXDeleteStyleGroup",
        "AXMarkStyleGroup", "AXHighlightStyleGroup",
        "HRInline",  // inline elements in pages read from a link (see DOMTree)
    ]

    /// `<summary>`: WebKit calls it a disclosure triangle, Chromium a button. Headings often sit inside.
    static func isDisclosure(_ n: WebNode) -> Bool {
        n.role == "AXDisclosureTriangle" || n.subrole == "AXSummary" || n.roleDescription == "disclosure triangle"
    }

    /// Rules that need no sizes, so the snapshot can apply them without walking into the subtree.
    /// Page-level header, footer and sidebar landmarks only count outside `<main>`/`<article>`:
    /// WebKit marks some in-article `<header>`s as banners, and an in-article `<aside>` is often a note.
    public static func structural(_ n: WebNode, insideContent: Bool) -> SkipReason? {
        if let reason = landmarks[n.subrole] {
            return insideContent && reason != .navigation ? nil : reason
        }
        if n.subrole == "AXFieldset" || n.subrole == "AXLandmarkForm" || n.roleDescription == "form" { return .forms }
        if n.subrole == "AXApplicationDialog" || n.subrole == "AXApplicationAlertDialog" { return .popups }
        return nil
    }

    static let labelReasons: [String: SkipReason] = [
        "advertisement": .ads, "advertisements": .ads, "ad": .ads, "ads": .ads, "sponsored": .ads,
        "comments": .comments, "comment section": .comments, "breadcrumb": .navigation, "breadcrumbs": .navigation,
        "table of contents": .toc, "on this page": .toc, "in this article": .toc, "contents": .toc,
        "related": .related, "related posts": .related, "related articles": .related,
        "share": .share, "share this": .share, "share this article": .share,
    ]

    /// Rules from DOM ids, classes and accessible labels (`class="comments"`, `id="sidebar"`, `aria-label="Advertisement"`).
    public static func byName(_ n: WebNode) -> SkipReason? {
        // A heading's id is usually its text as a slug (#comments, #table-of-contents): judged by text later.
        if n.role == "AXHeading" { return nil }
        if n.role != "AXLink" {
            let label = (n.label.isEmpty ? n.title : n.label).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let reason = labelReasons[label] { return reason }
        }
        let names = ([n.domID] + n.classes).map { $0.lowercased() }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        let tokens = names.flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
        func exact(_ words: Set<String>) -> Bool { tokens.contains(where: words.contains) }
        func prefixed(_ starts: [String]) -> Bool { tokens.contains { t in starts.contains { t.hasPrefix($0) } } }
        let joined = names.joined(separator: " ")

        if prefixed(["comment", "disqus"]) || exact(["respond", "replies"]) { return .comments }
        if exact(["ad", "ads", "adv", "advert", "adverts", "advertisement", "advertising", "adsbygoogle", "adslot",
                  "adunit", "adsense", "dfp", "sponsor", "sponsored", "sponsors", "promoted", "placement"])
            || prefixed(["advert", "sponsor", "adsense", "outbrain", "taboola"]) { return .ads }
        if prefixed(["share", "sharing", "social", "addthis", "sharethis"]) { return .share }
        if prefixed(["newsletter", "subscribe", "subscription", "signup", "mailchimp"]) { return .newsletter }
        if prefixed(["cookie", "consent", "gdpr"]) { return .cookies }
        if exact(["modal", "popup", "overlay", "lightbox"]) { return .popups }
        if exact(["toc"]) || joined.contains("table-of-contents") || joined.contains("tableofcontents") { return .toc }
        if exact(["nav", "navbar", "navigation", "menu", "breadcrumb", "breadcrumbs", "pagination", "pager", "skip", "skiplink"])
            || prefixed(["breadcrumb", "pagination", "navbar"]) { return .navigation }
        if prefixed(["sidebar", "widget"]) || exact(["aside", "rail"]) { return .sidebar }
        if prefixed(["related", "recommend", "trending", "readnext"]) { return .related }
        if exact(["footer", "colophon"]) { return .footer }
        if exact(["masthead"]) { return .header }
        return nil
    }
}

/// The readable part of a web page.
public struct Article: Sendable {
    /// Markdown-like text (`#` headings, `- ` items, `|` tables, fenced code) for `SpeechPlanner`.
    public var text: String
    public var title: String?
    /// Set when only the section under the pointer was taken.
    public var section: String?
    public var words: Int
    /// What was left out, in the order first met.
    public var skipped: [SkipReason]
    /// `WebNode.ref`s of the static text that was kept, in reading order.
    public var sourceRefs: [Int] = []

    public var skippedSummary: String? {
        skipped.isEmpty ? nil : "Skipped " + skipped.map(\.label).joined(separator: ", ")
    }
}

/// Picks the article out of a page tree (main landmark, else the largest `<article>`, else the
/// densest block), drops what isn't reading matter, and keeps its structure for the speech planner.
public enum ArticleExtractor {
    struct Block {
        enum Kind: Equatable { case heading(Int), paragraph, listItem, table, code, formula }
        var kind: Kind
        var text: String
        var y: CGFloat?
        var chars = 0
        var linkChars = 0
        var list = 0
        var refs: [Int] = []
    }

    /// `sectionAt`: a screen y inside the page; only the section whose heading is above it is kept.
    public static func extract(_ page: WebNode, sectionAt y: CGFloat? = nil) -> Article? {
        var tally = Tally()
        var root = chooseRoot(page)
        tallyOutside(page, root: root, into: &tally)
        if let body = contentBody(in: root) {
            tally.add(.extras)
            root = body
        }

        var serializer = Serializer(rootText: root.textLength, tally: tally)
        serializer.walk(root, isRoot: true)
        serializer.flush()
        tally = serializer.tally
        var blocks = serializer.blocks

        blocks = dropLinkLists(blocks, tally: &tally)
        blocks = dropBoilerplateSections(blocks, tally: &tally)
        blocks = dropEmptySections(blocks)
        blocks = blocks.enumerated().filter { i, b in i == 0 || b.text != blocks[i - 1].text || b.kind == .code || b.kind == .formula }.map(\.1)
        guard blocks.contains(where: { $0.kind != .code && $0.kind != .formula && !$0.text.isEmpty }) else { return nil }

        let title = blocks.first(where: { $0.kind == .heading(1) })?.text
        var section: String?
        if let y, let range = sectionRange(blocks, at: y) {
            section = blocks[range.lowerBound].text
            blocks = Array(blocks[range])
        }
        let text = render(blocks)
        let words = blocks.filter { $0.kind != .code && $0.kind != .formula }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        return Article(text: text, title: title, section: section, words: words, skipped: tally.order,
                       sourceRefs: blocks.flatMap(\.refs))
    }

    // MARK: - Root

    public static func chooseRoot(_ page: WebNode) -> WebNode {
        let mains = find(page) { $0.subrole == "AXLandmarkMain" }
        let articles = find(page) { $0.subrole == "AXDocumentArticle" }
        let largestArticle = articles.max { $0.textLength < $1.textLength }
        if let main = mains.max(by: { $0.textLength < $1.textLength }), main.textLength >= 200 { return main }
        if let a = largestArticle, a.textLength >= 200 { return a }
        // No landmarks: walk down while one child holds most of the text.
        var node = page
        while true {
            let total = node.textLength
            guard total > 0, let best = node.children.filter({ WebBoilerplate.byName($0) == nil && $0.role != WebNode.skippedRole })
                .max(by: { $0.textLength < $1.textLength }), Double(best.textLength) >= 0.7 * Double(total),
                  best.role != "AXStaticText" else { return node }
            node = best
        }
    }

    /// Class names sites give the container of the readable text itself (Markdown output,
    /// CMS post bodies, docs generators). Hugging Face, GitHub and Tailwind sites use `prose`
    /// or `markdown-body`; WordPress `entry-content`; Docusaurus `theme-doc-markdown`; MkDocs `md-content`.
    static let contentBodyClasses: Set<String> = [
        "prose", "markdown-body", "markdown", "entry-content", "post-content", "post-body", "article-content",
        "article-body", "articlebody", "story-body", "content-body", "theme-doc-markdown", "md-content",
        "rst-content", "blog-post-content", "single-post-content", "post__content", "article__content",
        "article__body", "c-entry-content", "td-post-content",
    ]

    /// Inside the main area, the text container when the area also holds page extras (a header
    /// with tags, a data preview, a sidebar): the largest container with a content-body class
    /// and at least 500 characters. Keeps the page's h1 when the container has none.
    static func contentBody(in root: WebNode) -> WebNode? {
        let bodies = find(root, isRoot: true) { n in
            n.textLength >= 500 && n.classes.contains { contentBodyClasses.contains($0.lowercased()) }
        }
        guard var body = bodies.max(by: { $0.textLength < $1.textLength }) else { return nil }
        // Only when what's around it is big and not already skipped as boilerplate: a byline and
        // an intro paragraph beside the post body stay; a data preview or tag header doesn't.
        func isBody(_ n: WebNode) -> Bool { n.classes == body.classes && n.textLength == body.textLength && n.frame == body.frame }
        func around(_ n: WebNode, inside: Bool) -> Int {
            if isBody(n) || n.role == WebNode.skippedRole { return 0 }
            if WebBoilerplate.structural(n, insideContent: inside) != nil || WebBoilerplate.byName(n) != nil { return 0 }
            if n.role == "AXStaticText" { return n.value.count }
            let nowInside = inside || n.subrole == "AXLandmarkMain" || n.subrole == "AXDocumentArticle"
            return n.children.reduce(0) { $0 + around($1, inside: nowInside) }
        }
        guard Double(around(root, inside: false)) >= 0.3 * Double(root.textLength) else { return nil }
        let isH1 = { (n: WebNode) in n.role == "AXHeading" && n.level == 1 }
        if !body.contains(where: isH1), let h1 = find(root, isRoot: true, isH1).first {
            body = WebNode(role: "AXGroup", children: [h1, body])
        }
        return body
    }

    /// Top-most nodes passing `test`, not looking inside embedded pages.
    static func find(_ n: WebNode, isRoot: Bool = true, _ test: (WebNode) -> Bool) -> [WebNode] {
        if !isRoot, n.role == "AXWebArea" { return [] }
        if test(n) { return [n] }
        return n.children.flatMap { find($0, isRoot: false, test) }
    }

    // MARK: - Tally

    struct Tally {
        var order: [SkipReason] = []
        mutating func add(_ r: SkipReason) { if !order.contains(r) { order.append(r) } }
    }

    /// Names what the page had around the article, for the "Skipped …" note.
    static func tallyOutside(_ page: WebNode, root: WebNode, into tally: inout Tally) {
        func walk(_ n: WebNode, inside: Bool, isRoot: Bool) {
            if n.role == WebNode.skippedRole { if let r = SkipReason(rawValue: n.subrole) { tally.add(r) }; return }
            if !isRoot, n.role == "AXWebArea" { tally.add(.embeds); return }
            if n.subrole == "AXLandmarkMain" || n.subrole == "AXDocumentArticle" { return } // the article side
            if let r = WebBoilerplate.structural(n, insideContent: inside) ?? WebBoilerplate.byName(n) { tally.add(r); return }
            for c in n.children { walk(c, inside: inside, isRoot: false) }
        }
        if root.subrole == "AXLandmarkMain" || root.subrole == "AXDocumentArticle" { walk(page, inside: false, isRoot: true) }
    }

    // MARK: - Serializing

    struct Serializer {
        let rootText: Int
        var tally: Tally
        var blocks: [Block] = []
        var pieces: [(text: String, frame: CGRect?, link: Bool, ref: Int)] = []
        var pendingKind: Block.Kind = .paragraph
        var listCounter = 0
        var currentList = 0

        init(rootText: Int, tally: Tally) { self.rootText = rootText; self.tally = tally }

        mutating func walk(_ n: WebNode, isRoot: Bool = false, inLink: Bool = false) {
            if n.role == WebNode.skippedRole {
                if let r = SkipReason(rawValue: n.subrole) { tally.add(r) }
                return
            }
            if !isRoot {
                if n.role == "AXWebArea" { tally.add(.embeds); return }
                if let r = WebBoilerplate.structural(n, insideContent: true) { tally.add(r); return }
                if let r = WebBoilerplate.byName(n), keepsGuard(n, r) == false { tally.add(r); return }
                // Small cards inside the article ("related posts" teasers, embedded tweets).
                if n.subrole == "AXDocumentArticle", n.textLength < 500 { tally.add(.related); return }
            }
            switch n.role {
            case "AXImage", "AXListMarker":
                return
            case "AXStaticText":
                if !n.value.isEmpty { pieces.append((n.value, n.frame, inLink, n.ref)) }
                return
            case "AXHeading":
                flush()
                // The heading's own text: its computed title can include buttons inside it
                // ("phonon-40m Copy model name to clipboard Like 183").
                let own = inlineText(n)
                let text = clean(own.isEmpty ? n.title : own)
                if !text.isEmpty {
                    blocks.append(Block(kind: .heading(max(1, min(6, n.level == 0 ? 2 : n.level))), text: text,
                                        y: n.frame?.minY, chars: text.count, refs: textRefs(n)))
                }
                return
            case "AXList":
                flush()
                listCounter += 1
                let outer = currentList
                for item in n.children where item.role != "AXListMarker" {
                    currentList = listCounter
                    if n.subrole != "AXDescriptionList", item.role == "AXGroup", WebBoilerplate.byName(item) == nil {
                        pendingKind = .listItem
                        for c in item.children { walk(c) }
                    } else {
                        pendingKind = n.subrole == "AXDescriptionList" ? .paragraph : .listItem
                        walk(item)
                    }
                    flush()
                }
                pendingKind = .paragraph
                currentList = outer
                return
            case "AXTable", "AXGrid":
                flush()
                if let table = tableText(n) {
                    blocks.append(Block(kind: .table, text: table, y: n.frame?.minY, chars: table.count, refs: textRefs(n)))
                }
                return
            case "AXLink":
                for c in n.children { walk(c, inLink: true) }
                return
            case "AXSplitter":
                flush()
                return
            default:
                break
            }
            if WebBoilerplate.isDisclosure(n) {
                // Keep headings inside a <summary>, skip its other text ("Show more").
                for c in n.children where c.role == "AXHeading" { walk(c) }
                return
            }
            if WebBoilerplate.controlRoles.contains(n.role) { return }
            if isCodeBlock(n) {
                flush()
                blocks.append(Block(kind: .code, text: "", y: n.frame?.minY))
                return
            }
            // Maths (MathML, KaTeX, MathJax): a word inside a sentence, a skipped block on its own line.
            if isMath(n) {
                // Inline when it sits on the line of the text before it (or positions are unknown).
                let inline = !isDisplayMath(n) && (isInline(n) || (!pieces.isEmpty && (n.frame == nil || pieces.last?.frame == nil)))
                // Kept as LaTeX, so notes show the formula; the voice says "formula" or skips it.
                let tex = MathTeX.latex(from: n)
                if inline {
                    pieces.append((" " + (tex.isEmpty ? NonSpeech.inlineFormula : "$\(tex)$") + " ", n.frame, inLink, -1))
                } else {
                    flush()
                    blocks.append(Block(kind: .formula, text: tex, y: n.frame?.minY))
                }
                return
            }
            // Footnote markers like ¹ or [3] that link to the notes.
            if n.subrole == "AXSuperscriptStyleGroup", n.contains(where: { $0.role == "AXLink" }) { return }

            if isInline(n) {
                for c in n.children { walk(c, inLink: inLink) }
            } else {
                flush()
                let isTerm = n.subrole == "AXTerm"
                for c in n.children { walk(c, inLink: inLink) }
                if isTerm, !pieces.isEmpty { pieces.append((":", nil, false, -1)) }
                flush()
            }
        }

        /// Large or title-bearing subtrees are not dropped on a weak name match ("content-with-sidebar").
        func keepsGuard(_ n: WebNode, _ r: SkipReason) -> Bool {
            if n.contains(where: { $0.role == "AXHeading" && $0.level == 1 }) { return true }
            if !r.isStrong, rootText > 0, Double(n.textLength) >= 0.5 * Double(rootText) { return true }
            return false
        }

        func isInline(_ n: WebNode) -> Bool {
            if WebBoilerplate.inlineSubroles.contains(n.subrole) { return true }
            // A group that starts on the line the previous text is on, and is about one line high.
            guard let f = n.frame, let last = pieces.last?.frame, f.height > 0 else { return false }
            return f.minY < last.maxY - 1 && f.minX >= last.minX - 1 && f.height <= max(last.height, 12) * 1.6 + 2
        }

        static let mathClasses: Set<String> = ["katex", "katex-display", "MathJax", "MathJax_Display", "MathJax_Preview",
                                               "mjx-container", "mwe-math-element", "math-container"]

        func isMath(_ n: WebNode) -> Bool {
            n.subrole == "AXDocumentMath" || n.role == "AXMath" || n.roleDescription.lowercased() == "math"
                || n.classes.contains(where: Self.mathClasses.contains)
        }

        func isDisplayMath(_ n: WebNode) -> Bool {
            n.classes.contains { ["katex-display", "MathJax_Display", "mwe-math-fallback-image-display"].contains($0) }
                || n.title.contains("display=\"block\"")
        }

        func isCodeBlock(_ n: WebNode) -> Bool {
            if n.subrole == "AXPreformattedStyleGroup" { return true }
            if n.subrole == "AXCodeStyleGroup" { return n.contains { $0.role == "AXStaticText" && $0.value.contains("\n") } }
            return false
        }

        func textRefs(_ n: WebNode) -> [Int] {
            n.role == "AXStaticText" ? (n.ref >= 0 ? [n.ref] : []) : n.children.flatMap(textRefs)
        }

        func inlineText(_ n: WebNode) -> String {
            if n.role == "AXStaticText" { return n.value }
            if n.role == "AXImage" || WebBoilerplate.controlRoles.contains(n.role) && !WebBoilerplate.isDisclosure(n) { return "" }
            return n.children.map(inlineText).joined()
        }

        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                // Screen-reader hints on links.
                .replacingOccurrences(of: #"\s*\((external|opens in (a )?new (tab|window)|link is external)\)"#, with: "",
                                      options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Emits the collected inline text as one block. The pending kind (list item) waits for text.
        mutating func flush() {
            guard !pieces.isEmpty else { return }
            defer { pieces = []; pendingKind = .paragraph }
            var text = ""
            var linkChars = 0
            var last: (text: String, frame: CGRect?, link: Bool, ref: Int)?
            for p in pieces {
                // Separate pieces that touch without a space but sit apart on screen.
                if let l = last, let a = l.text.last, let b = p.text.first, (a.isLetter || a.isNumber), (b.isLetter || b.isNumber),
                   let lf = l.frame, let pf = p.frame, pf.minX > lf.maxX + 1 || pf.minY >= lf.maxY - 1 {
                    text += " "
                }
                text += p.text
                if p.link { linkChars += clean(p.text).count }
                last = p
            }
            text = clean(text)
            if pendingKind == .listItem { // WebKit includes the marker in the item's text
                text = text.replacingOccurrences(of: #"^([•◦▪‣·*–-]|\d{1,3}[.)])\s+"#, with: "", options: .regularExpression)
            }
            guard !text.isEmpty, text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            let y = pieces.first(where: { $0.frame != nil })?.frame?.minY
            blocks.append(Block(kind: pendingKind, text: text, y: y, chars: text.count, linkChars: linkChars,
                                list: pendingKind == .listItem ? currentList : 0, refs: pieces.map(\.ref).filter { $0 >= 0 }))
        }

        func tableText(_ table: WebNode) -> String? {
            let rows = table.children.filter { $0.role == "AXRow" }
            var lines: [String] = []
            for row in rows {
                let cells = row.children.map { clean(inlineText($0)).replacingOccurrences(of: "|", with: "/") }
                guard cells.contains(where: { !$0.isEmpty }) else { continue }
                lines.append("| " + cells.map { $0.isEmpty ? "-" : $0 }.joined(separator: " | ") + " |")
                if lines.count == 1, table.hasColumnHeaders, rows.count > 1 {
                    lines.append("|" + String(repeating: "---|", count: cells.count))
                }
            }
            if rows.allSatisfy({ $0.children.count <= 1 }) { // a one-column table is a list of lines
                let plain = lines.filter { !$0.hasPrefix("|-") }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "| ")) }
                return plain.isEmpty ? nil : plain.joined(separator: "\n\n")
            }
            // Mostly empty cells: an interactive grid (buttons, icons) with nothing to read.
            // Data cells only: below the first row, right of the first column.
            let data = lines.filter { !$0.hasPrefix("|-") }.dropFirst().flatMap {
                $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.dropFirst()
            }
            if !data.isEmpty, Double(data.filter { $0 == "-" }.count) >= 0.5 * Double(data.count) { return nil }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    // MARK: - Clean-up passes

    /// Lists that are nearly all links with short items (tag clouds, tables of contents, "more posts").
    static func dropLinkLists(_ blocks: [Block], tally: inout Tally) -> [Block] {
        var out: [Block] = []
        var i = 0
        while i < blocks.count {
            let b = blocks[i]
            if b.kind == .listItem, b.list != 0 {
                var j = i
                while j < blocks.count, blocks[j].kind == .listItem, blocks[j].list == b.list { j += 1 }
                let items = blocks[i..<j]
                let chars = items.reduce(0) { $0 + $1.chars }, links = items.reduce(0) { $0 + $1.linkChars }
                if items.count >= 3, chars > 0, Double(links) >= 0.85 * Double(chars), chars / items.count <= 60 {
                    tally.add(.linkLists)
                } else {
                    out += items
                }
                i = j
                continue
            }
            // A short line that is only a link ("Learn how to contribute", "Next post →").
            if b.kind == .paragraph, b.chars < 160, Double(b.linkChars) >= 0.85 * Double(b.chars) {
                tally.add(.linkLists)
            } else {
                out.append(b)
            }
            i += 1
        }
        return out
    }

    static let anywhereHeadings: [(String, SkipReason)] = [
        (#"table of contents|^contents$|^on this page$|^in this (article|page|post)$|^jump to"#, .toc),
        (#"^(leave|post|add|write) a (reply|comment|response)|^join the (discussion|conversation)|^\d+ (thoughts|responses|comments) (on|to)"#, .comments),
        (#"^share (this|the) (article|post|page|story)$|^share this$"#, .share),
    ]
    /// Only near the end of the page: a "Comments" or "Related" heading early on is likely real content.
    static let trailingHeadings: [(String, SkipReason)] = [
        (#"^(\d+ )?(comments?|responses|replies)( \(\d+\))?$"#, .comments),
        (#"^(related( posts| articles| stories| reading| content)?|you (might|may) also like|recommended( for you| reading)?|more (from|like this|stories|articles)|read next|popular( posts)?)$"#, .related),
        (#"^(subscribe|sign up|newsletter|get (the|our) newsletter|stay (updated|in touch))"#, .newsletter),
    ]

    /// Removes a boilerplate heading and everything under it up to the next heading of the same or higher rank.
    static func dropBoilerplateSections(_ blocks: [Block], tally: inout Tally) -> [Block] {
        var out: [Block] = []
        var skipLevel: Int?
        for (i, b) in blocks.enumerated() {
            if case .heading(let level) = b.kind {
                if let s = skipLevel, level > s { continue }
                skipLevel = nil
                let t = b.text.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
                let late = Double(i) >= 0.5 * Double(blocks.count)
                let rules = anywhereHeadings + (late ? trailingHeadings : [])
                if let (_, reason) = rules.first(where: { t.range(of: $0.0, options: .regularExpression) != nil }) {
                    tally.add(reason)
                    skipLevel = level
                    continue
                }
                out.append(b)
            } else if skipLevel == nil {
                out.append(b)
            }
        }
        return out
    }

    /// Headings with nothing under them (their content was dropped).
    static func dropEmptySections(_ blocks: [Block]) -> [Block] {
        var out = blocks
        var changed = true
        while changed {
            changed = false
            for i in stride(from: out.count - 1, through: 0, by: -1) {
                guard case .heading(let level) = out[i].kind else { continue }
                let next = i + 1 < out.count ? out[i + 1] : nil
                var empty = next == nil
                if let next, case .heading(let nextLevel) = next.kind, nextLevel <= level { empty = true }
                if empty { out.remove(at: i); changed = true }
            }
        }
        return out
    }

    /// From the last heading above `y`, in document order, to the next heading of the same or
    /// higher rank. Nil when that heading is the page title or there is none (read everything).
    /// Walks in order and stops at the first heading below `y`: Chromium clamps off-screen frames
    /// to the viewport's edges, and content further down (collapsed, not yet laid out) can report
    /// the top edge again, so positions alone are not in order.
    static func sectionRange(_ blocks: [Block], at y: CGFloat) -> Range<Int>? {
        var best: Int?
        for (i, b) in blocks.enumerated() {
            guard case .heading = b.kind, let by = b.y else { continue }
            if by > y + 2 { break }
            best = i
        }
        guard let h = best, case .heading(let level) = blocks[h].kind, level > 1 else { return nil }
        var end = h + 1
        while end < blocks.count {
            if case .heading(let l) = blocks[end].kind, l <= level { break }
            end += 1
        }
        return h..<end
    }

    static func render(_ blocks: [Block]) -> String {
        var out: [String] = []
        for (i, b) in blocks.enumerated() {
            switch b.kind {
            case .heading(let level): out.append(String(repeating: "#", count: level) + " " + b.text)
            case .listItem:
                // Consecutive items stay on adjacent lines; the planner reads each as a list item.
                let line = "- " + b.text
                if i > 0, blocks[i - 1].kind == .listItem, !out.isEmpty { out[out.count - 1] += "\n" + line } else { out.append(line) }
            case .paragraph:
                // Known paragraphs end with punctuation, so the planner doesn't take a short one for a heading.
                let t = b.text
                out.append(t.last.map { $0.isLetter || $0.isNumber || $0 == ")" } == true ? t + "." : t)
            case .table: out.append(b.text)
            case .code: out.append("```\n```")
            case .formula: out.append(b.text.isEmpty ? NonSpeech.displayFormula : "$$\n\(b.text)\n$$")
            }
        }
        return out.joined(separator: "\n\n")
    }
}
