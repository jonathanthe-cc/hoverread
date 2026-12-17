import Foundation
import HoverReadCore
import PDFKit

/// A PDF split into chapters (or sections) to read one at a time, with its table of contents for
/// the mini player's sidebar. Built from the PDF's outline, else from "Chapter 3" headings in its text.
/// PDFKit isn't safe to use from several threads at once, so all document work runs on one queue.
final class PDFBook: @unchecked Sendable {
    let url: URL
    /// Every outline entry, in reading order.
    let entries: [OutlineEntry]
    /// Indexes into `entries` of the pieces read one at a time.
    let units: [Int]
    let pageCount: Int
    /// What a unit is called: "Chapter" for books, "Section" for papers and reports.
    let unitName: String
    private let document: PDFDocument

    private static let queue = DispatchQueue(label: "HoverRead.PDFBook")
    private static var cache: [URL: (date: Date?, book: PDFBook?)] = [:]

    private init(url: URL, document: PDFDocument, entries: [OutlineEntry], level: Int) {
        self.url = url
        self.document = document
        self.entries = entries
        self.pageCount = document.pageCount
        units = PDFChapters.units(entries, level: level)
        let titles = units.map { entries[$0].title.lowercased() }
        unitName = titles.contains { $0.hasPrefix("chapter") || $0.hasPrefix("part ") } || document.pageCount > 120 ? "Chapter" : "Section"
    }

    /// The book for a PDF file, or nil when it has fewer than two chapters. Cached until the file changes.
    static func open(_ url: URL) -> PDFBook? {
        queue.sync {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let hit = cache[url], hit.date == date { return hit.book }
            let book = load(url)
            if cache.count > 8 { cache.removeAll() }
            cache[url] = (date, book)
            return book
        }
    }

    private static func load(_ url: URL) -> PDFBook? {
        guard let doc = PDFDocument(url: url), doc.pageCount > 1 else { return nil }
        var raw: [OutlineEntry] = []
        if let root = doc.outlineRoot { collect(root, level: -1, doc: doc, into: &raw) }
        var entries = PDFChapters.cleaned(raw, pageCount: doc.pageCount)
        if entries.count < 2 {
            let pages = (0..<min(doc.pageCount, 2000)).map { doc.page(at: $0)?.string ?? "" }
            entries = PDFChapters.detect(pages: pages)
        }
        guard entries.count >= 2 else { return nil }
        // Text before the first chapter (a title page, a preface without a bookmark) gets its own piece.
        if entries[0].page > 0 {
            entries.insert(OutlineEntry(title: "Opening pages", level: 0, page: 0), at: 0)
        }
        let level = PDFChapters.readingLevel(entries, pageCount: doc.pageCount)
        let book = PDFBook(url: url, document: doc, entries: entries, level: level)
        return book.units.count >= 2 ? book : nil
    }

    private static func collect(_ node: PDFOutline, level: Int, doc: PDFDocument, into out: inout [OutlineEntry]) {
        if level >= 0, let dest = node.destination ?? (node.action as? PDFActionGoTo)?.destination,
           let page = dest.page {
            let index = doc.index(for: page)
            let y = dest.point.y
            out.append(OutlineEntry(title: node.label ?? "", level: level, page: index,
                                    y: y == kPDFDestinationUnspecifiedValue || y.isNaN ? nil : Double(y)))
        }
        guard level < 3 else { return }
        for i in 0..<node.numberOfChildren {
            if let child = node.child(at: i) { collect(child, level: level + 1, doc: doc, into: &out) }
        }
    }

    // MARK: - Units

    func unit(containingPage page: Int) -> Int? {
        PDFChapters.unit(containingPage: page, entries: entries, units: units)
    }

    func title(ofUnit u: Int) -> String { entries[units[u]].title }

    /// "Chapter 3 of 12".
    func label(ofUnit u: Int) -> String { "\(unitName) \(u + 1) of \(units.count)" }

    func sections(ofUnit u: Int) -> [Int] {
        PDFChapters.sections(ofUnit: u, entries: entries, units: units)
    }

    /// A unit's text, with its title and its sections' titles as headings, without running
    /// heads and page numbers. Runs on the document queue; call off the main thread for big books.
    func text(ofUnit u: Int) -> String {
        Self.queue.sync { makeText(ofUnit: u) }
    }

    private func makeText(ofUnit u: Int) -> String {
        guard units.indices.contains(u) else { return "" }
        let start = units[u]
        let endEntry: OutlineEntry? = u + 1 < units.count ? entries[units[u + 1]] : nil
        let sectionIndexes = sections(ofUnit: u)
        // Boundaries: the unit's start, each section's start, then the next unit (or the end).
        let marks = [start] + sectionIndexes
        let lastPage = min(pageCount - 1, endEntry.map { $0.y == nil ? max($0.page - 1, entries[start].page) : $0.page } ?? pageCount - 1)
        let pageTexts = (entries[start].page...lastPage).map { document.page(at: $0)?.string ?? "" }
        let heads = PDFChapters.runningHeads(pages: pageTexts)
            .union(PDFChapters.continuedHeads(titles: marks.map { entries[$0].title }))

        var out: [String] = []
        for (k, mark) in marks.enumerated() {
            let from = entries[mark]
            let to: OutlineEntry? = k + 1 < marks.count ? entries[marks[k + 1]] : endEntry
            var body = text(from: from, to: to, heads: heads)
            body = PDFChapters.dropLeadingTitle(body, title: from.title)
            out.append((k == 0 ? "# " : "## ") + from.title)
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(body) }
        }
        return out.joined(separator: "\n\n")
    }

    /// The text between two outline positions, page by page, each page cleaned. Pages are joined
    /// with a single line break so a paragraph running over a page break stays one paragraph.
    private func text(from: OutlineEntry, to: OutlineEntry?, heads: Set<String>) -> String {
        let lastPage = to.map { $0.y == nil ? $0.page - 1 : $0.page } ?? pageCount - 1
        guard lastPage >= from.page else { return "" }
        var pieces: [String] = []
        for index in from.page...min(lastPage, pageCount - 1) {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            let top = (index == from.page ? from.y.map { CGFloat($0) + 2 } : nil) ?? box.maxY
            let bottom = (index == to?.page ? to?.y.map { CGFloat($0) + 2 } : nil) ?? box.minY
            var piece: String
            if top >= box.maxY - 1, bottom <= box.minY + 1 {
                piece = page.string ?? ""
            } else {
                guard top > bottom else { continue }
                let sel = page.selection(for: CGRect(x: box.minX, y: bottom, width: box.width, height: top - bottom))
                piece = sel?.string ?? ""
            }
            piece = PDFChapters.clean(piece, heads: heads).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
        }
        return pieces.joined(separator: "\n")
    }
}

/// A reading of one unit of a PDF book, for the mini player's table of contents.
struct BookPosition {
    let book: PDFBook
    let unit: Int
    /// The reading is the whole unit (⌃⌥C or the contents), not just a page of it.
    var wholeUnit = false
}
