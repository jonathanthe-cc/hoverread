import Foundation

/// One entry of a PDF's table of contents: from its outline (bookmarks), or found in its text.
public struct OutlineEntry: Equatable, Sendable {
    public var title: String
    /// 0 for top-level entries.
    public var level: Int
    /// Zero-based page index.
    public var page: Int
    /// Where on the page it starts, in PDF page coordinates (from the bottom). Nil: the top of the page.
    public var y: Double?

    public init(title: String, level: Int, page: Int, y: Double? = nil) {
        self.title = title
        self.level = level
        self.page = page
        self.y = y
    }
}

/// Splits a PDF into chapters (or sections) to read one at a time, from its outline or, when it
/// has none, from "Chapter 3" style headings at the top of pages. PDFKit-free, so it can be checked.
public enum PDFChapters {
    /// Entries in reading order, with untitled ones and ones that point backwards dropped
    /// (some outlines list an index or a cover out of order).
    public static func cleaned(_ entries: [OutlineEntry], pageCount: Int) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        for var e in entries {
            e.title = e.title.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            guard !e.title.isEmpty, e.page >= 0, e.page < max(pageCount, 1) else { continue }
            if let last = out.last, (e.page, -(e.y ?? .infinity)) < (last.page, -(last.y ?? .infinity)) { continue }
            out.append(e)
        }
        // Levels relative to the shallowest one.
        let base = out.map(\.level).min() ?? 0
        return out.map { var e = $0; e.level -= base; return e }
    }

    /// The outline level that holds the chapters: the shallowest one with enough entries for
    /// chapter-sized reads. A book with "Part I, Part II" on top reads by the chapters inside them.
    public static func readingLevel(_ entries: [OutlineEntry], pageCount: Int) -> Int {
        let deepest = min(entries.map(\.level).max() ?? 0, 2)
        for level in 0...max(deepest, 0) {
            let count = entries.filter { $0.level <= level }.count
            if count >= 4 && Double(pageCount) / Double(count) <= 50 { return level }
        }
        return deepest
    }

    /// Indexes of the entries read as one piece each: every entry at the reading level or above.
    public static func units(_ entries: [OutlineEntry], level: Int) -> [Int] {
        entries.indices.filter { entries[$0].level <= level }
    }

    /// The unit (index into `units`) that holds page `page`: the last one starting on or before it.
    public static func unit(containingPage page: Int, entries: [OutlineEntry], units: [Int]) -> Int? {
        guard !units.isEmpty else { return nil }
        return units.lastIndex { entries[$0].page <= page } ?? 0
    }

    /// The sections inside unit `u`: the entries one level below it, up to the next unit.
    public static func sections(ofUnit u: Int, entries: [OutlineEntry], units: [Int]) -> [Int] {
        guard units.indices.contains(u) else { return [] }
        let start = units[u], end = u + 1 < units.count ? units[u + 1] : entries.count
        let level = entries[start].level + 1
        return Array(start + 1 ..< end).filter { entries[$0].level == level }
    }

    // MARK: - Chapters found in the text

    private static let chapterLine = try! NSRegularExpression(
        pattern: #"^(chapter|part|book|section|kapitel|chapitre|cap[ií]tulo)\s+([0-9]+|[ivxlc]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)\b[.:]?"#,
        options: [.caseInsensitive])

    /// Chapters from the pages' text when the PDF has no outline: a "Chapter 3" line among the
    /// first lines of a page, with the title line under it. Only one kind of heading counts (the
    /// "Chapter" lines, or the "Part" lines), each number once (a running head repeats it on every
    /// page), and the numbers must start at one or two, so a stray "Chapter 9" doesn't split the book.
    public static func detect(pages: [String]) -> [OutlineEntry] {
        var found: [(kind: String, number: Int, entry: OutlineEntry)] = []
        for (index, text) in pages.enumerated() {
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !isPageNumber($0) }
                .prefix(4)
            for (i, line) in lines.enumerated() where line.count <= 60 {
                let range = NSRange(line.startIndex..., in: line)
                guard let m = chapterLine.firstMatch(in: line, range: range),
                      let kindRange = Range(m.range(at: 1), in: line), let numberRange = Range(m.range(at: 2), in: line),
                      let number = number(String(line[numberRange])) else { continue }
                if line.range(of: #"\b(continued|cont'd|\(cont\.?\))"#, options: [.regularExpression, .caseInsensitive]) != nil { break }
                var title = line
                let rest = Array(lines.dropFirst(i + 1))
                if let next = rest.first, next.count <= 70, next.split(separator: " ").count <= 10,
                   !(next.last.map { ".,;".contains($0) } ?? false), line.count <= 16 {
                    title += ": " + next
                }
                found.append((line[kindRange].lowercased(), number, OutlineEntry(title: title, level: 0, page: index)))
                break
            }
        }
        // The kind of heading with the most different numbers.
        let kinds = Dictionary(grouping: found, by: \.kind)
        guard let best = kinds.max(by: { Set($0.value.map(\.number)).count < Set($1.value.map(\.number)).count })?.value
        else { return [] }
        var seen: Set<Int> = []
        let entries = best.filter { seen.insert($0.number).inserted }
        guard entries.count >= 2, let first = entries.first, first.number <= 2 else { return [] }
        return entries.map(\.entry)
    }

    private static let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                                      "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                                      "eighteen", "nineteen", "twenty"]

    /// "3", "iii" or "three" as a number.
    static func number(_ s: String) -> Int? {
        let l = s.lowercased()
        if let n = Int(l) { return n }
        if let i = numberWords.firstIndex(of: l) { return i + 1 }
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        var total = 0, previous = 0
        for ch in l.reversed() {
            guard let v = values[ch] else { return nil }
            total += v < previous ? -v : v
            previous = max(previous, v)
        }
        return total > 0 ? total : nil
    }

    // MARK: - Cleaning the text

    /// Running heads and feet: lines (digits aside) that open or close at least three pages and
    /// over a third of them, like "CHAPTER 3. THE TITLE 45" or a journal's name.
    public static func runningHeads(pages: [String]) -> Set<String> {
        var seen: [String: Int] = [:]
        for page in pages {
            let lines = page.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let edges = Set(lines.prefix(2) + lines.suffix(2)).map(headKey).filter { $0.count >= 3 }
            for key in Set(edges) { seen[key, default: 0] += 1 }
        }
        let needed = max(3, Int((Double(pages.count) / 3).rounded(.up)))
        return Set(seen.filter { $0.value >= needed }.keys)
    }

    /// A page's text without its running head and foot or a page number line.
    public static func clean(_ text: String, heads: Set<String>) -> String {
        var lines = text.components(separatedBy: .newlines)
        func drop(at index: Int) -> Bool {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            return isPageNumber(line) || (!heads.isEmpty && heads.contains(headKey(line)))
        }
        // Only at the page's edges: the same words in a paragraph stay.
        for _ in 0..<2 {
            while let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), drop(at: i) { lines.remove(at: i) }
            while let i = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), drop(at: i) { lines.remove(at: i) }
        }
        return lines.joined(separator: "\n")
    }

    /// Removes the heading lines that open a chapter's text when they repeat its title, so the
    /// title is read once ("Chapter 3" then "The Title" for "Chapter 3: The Title").
    public static func dropLeadingTitle(_ text: String, title: String) -> String {
        let target = key(title)
        guard !target.isEmpty else { return text }
        var lines = text.components(separatedBy: .newlines)
        var consumed = ""
        var cut = 0
        var index = 0
        while index < lines.count, index < 8 {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            index += 1
            if line.isEmpty { if cut == index - 1 { cut = index }; continue }
            let k = key(line)
            // Section numbers aside ("3.2.1 Attention"), a heading line is no longer than the title.
            guard !k.isEmpty, k.filter({ !$0.isNumber }).count <= target.count + 2 else { break }
            // "Chapter 3" over "The Title", when the outline says only "The Title".
            if consumed.isEmpty, !target.hasPrefix(k), line.count <= 20,
               chapterLine.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                cut = index
                continue
            }
            let joined = consumed + k
            // The lines spell the title, or the title with or without its number ("3 Results", "Results").
            if target.contains(joined) || joined.hasSuffix(target) {
                consumed = joined
                cut = index
                if consumed.count >= target.count - 1 { break }
            } else { break }
        }
        guard consumed.count * 2 >= target.count else { return text }
        lines.removeFirst(cut)
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// Lowercase letters and digits only, for comparing titles with headings.
    public static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Running heads a document's own headings make: "Taxation continued" at the top of later pages.
    public static func continuedHeads(titles: [String]) -> Set<String> {
        Set(titles.flatMap { [headKey($0 + " continued"), headKey($0 + " (continued)"), headKey($0 + " cont'd")] })
    }

    private static func headKey(_ line: String) -> String {
        String(key(line).filter { !$0.isNumber })
    }

    private static let romanNumeral = try! NSRegularExpression(pattern: #"^[ivxlcdm]{1,7}$"#, options: [.caseInsensitive])

    /// "12", "- 12 -", "Page 12", "12 of 300", "xiv".
    static func isPageNumber(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: CharacterSet(charactersIn: " -–—·|")).lowercased()
        guard !l.isEmpty, l.count <= 14 else { return false }
        if l.allSatisfy(\.isNumber) { return true }
        if l.range(of: #"^(page|p\.)?\s*\d+(\s*(of|/)\s*\d+)?$"#, options: .regularExpression) != nil { return true }
        return romanNumeral.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil && l.count <= 5
    }
}
