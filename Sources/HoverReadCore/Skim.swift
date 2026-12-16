import Foundation

/// Smart skim: a language model reads the page split into numbered blocks and picks the ones worth
/// reading for a quick summary. It answers with block numbers, never rewritten text, so every
/// passage is the page's own words: it can be read aloud, found and highlighted on screen, and saved.
public enum Skim {
    // MARK: Blocks

    public struct Block: Equatable, Sendable {
        public enum Kind: String, Sendable { case heading, paragraph, listItem, table, formula }
        public var kind: Kind
        /// As in the source (Markdown-like for articles), so the reading plan treats it the same way.
        public var text: String
        /// 1–6 for headings, 0 otherwise.
        public var level: Int
        public var words: Int

        public init(kind: Kind, text: String, level: Int = 0) {
            self.kind = kind
            self.text = text
            self.level = level
            words = text.split(whereSeparator: \.isWhitespace).count
        }

        /// The heading without its `#` marks.
        public var plain: String {
            kind == .heading ? text.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) : text
        }
    }

    /// Paragraphs longer than this are split into sentence groups, so a pick stays a short read.
    static let longBlock = 1_400

    /// Splits captured text into blocks: headings, paragraphs, list items, tables and formulas.
    /// Code is left out (it isn't read aloud either). Formulas aren't picked on their own; they
    /// come along with the passage they follow, so notes keep them.
    public static func blocks(from text: String) -> [Block] {
        var out: [Block] = []
        var lines: [String] = []
        var inCode = false
        var inMath = false
        var math: [String] = []

        func flush() {
            defer { lines = [] }
            guard !lines.isEmpty else { return }
            var rest = lines[...]
            // "# Title" directly above its text.
            if let first = rest.first, let level = headingLevel(first) {
                out.append(Block(kind: .heading, text: first, level: level))
                rest = rest.dropFirst()
                guard !rest.isEmpty else { return }
            }
            if rest.contains(where: { $0.contains("\t") || $0.hasPrefix("|") || $0.hasPrefix("│") }) {
                out.append(Block(kind: .table, text: rest.joined(separator: "\n")))
                return
            }
            if let first = rest.first, isListItem(first) {
                var item = ""
                for line in rest {
                    if isListItem(line), !item.isEmpty { out.append(Block(kind: .listItem, text: item)); item = "" }
                    item += item.isEmpty ? line : "\n" + line
                }
                if !item.isEmpty { out.append(Block(kind: .listItem, text: item)) }
                return
            }
            let paragraph = rest.joined(separator: "\n")
            guard paragraph.count > longBlock else { out.append(Block(kind: .paragraph, text: paragraph)); return }
            let groups = TextChunker.groups(TextChunker.sentences(paragraph, maxLength: 600),
                                            firstLimit: longBlock / 2, limit: longBlock / 2)
            out += groups.map { Block(kind: .paragraph, text: $0) }
        }

        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { flush(); inCode.toggle(); continue }
            if inCode { continue }
            // Formulas: `$$ … $$` and `\\[ … \\]` blocks, and lines that are only maths, each one block.
            if inMath {
                math.append(line)
                if line.hasSuffix("$$") || line.hasPrefix("\\]") {
                    inMath = false
                    out.append(Block(kind: .formula, text: math.joined(separator: "\n")))
                    math = []
                }
                continue
            }
            if line.hasPrefix("$$") || line.hasPrefix("\\[") {
                flush()
                if line.count > 4 && (line.hasSuffix("$$") || line.hasSuffix("\\]")) {
                    out.append(Block(kind: .formula, text: line))
                } else {
                    inMath = true
                    math = [line]
                }
                continue
            }
            if line == NonSpeech.displayFormula { flush(); continue }
            if !line.contains("|"), headingLevel(line) == nil, NonSpeech.isFormulaLine(line) {
                flush()
                out.append(Block(kind: .formula, text: line))
                continue
            }
            if line.isEmpty { flush(); continue }
            if headingLevel(line) != nil { flush() }
            lines.append(line)
        }
        flush()
        return out.filter { $0.words > 0 }
    }

    static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    static func isListItem(_ line: String) -> Bool {
        if ["- ", "• ", "* ", "– "].contains(where: line.hasPrefix) { return true }
        return line.range(of: #"^\d{1,3}[.)] "#, options: .regularExpression) != nil
    }

    // MARK: Length

    public enum Length: String, CaseIterable, Sendable {
        case brief, standard, detailed

        public var title: String {
            switch self {
            case .brief: return "Brief: about a tenth of the page"
            case .standard: return "Standard: about a fifth"
            case .detailed: return "Detailed: about a third"
            }
        }

        var share: Double {
            switch self {
            case .brief: return 0.1
            case .standard: return 0.2
            case .detailed: return 0.33
            }
        }
    }

    /// Words to pick, and the most blocks to pick, for a page.
    public struct Budget: Equatable, Sendable {
        public var words: Int
        public var blocks: Int
        public init(words: Int, blocks: Int) {
            self.words = words
            self.blocks = blocks
        }
    }

    public static func budget(for blocks: [Block], length: Length) -> Budget {
        let total = blocks.filter { $0.kind != .heading && $0.kind != .formula }.reduce(0) { $0 + $1.words }
        let words = min(1_500, max(60, Int(Double(total) * length.share)))
        return Budget(words: words, blocks: max(2, min(30, words / 35)))
    }

    // MARK: Asking a model

    /// What the model is asked (Gemini and Apple's on-device model get the same brief).
    public static func instructions(_ budget: Budget) -> String {
        """
        You help someone skim a page they don't have time to read in full. The page is split into numbered \
        blocks. Choose the blocks worth reading for a quick but faithful summary of it: the main point or \
        thesis, key definitions, how things work, findings, conclusions, steps and numbers that matter, and \
        anything surprising. Skip scene-setting introductions, anecdotes, repetition, examples that only \
        illustrate a point already chosen, asides, navigation, ads, sign-up prompts and comments.
        Pick about \(budget.words) words in total and at most \(budget.blocks) blocks, spread over the page's \
        main sections. Most important first. Headings are there for context: don't pick them.
        Don't pick a long table unless the page is mainly that table.
        For each pick give "block", its number, and "why": three to six words of your own on what that \
        block tells the reader.
        Also write "summary": one or two plain sentences on what the page is about.
        Write the summary and reasons in the language of the page.
        """
    }

    /// The blocks as the model sees them: "[12] text", headings marked, long tables cut.
    public static func prompt(title: String?, blocks: [Block], range: Range<Int>? = nil) -> String {
        let range = range ?? blocks.indices
        var out = title.map { "Title: \($0)\n\n" } ?? ""
        for i in range {
            let b = blocks[i]
            switch b.kind {
            case .heading: out += "[\(i)] (heading) \(b.plain)\n"
            case .formula: out += "[\(i)] (formula) \(String(b.text.prefix(200)).replacingOccurrences(of: "\n", with: " "))\n"
            case .table: out += "[\(i)] (table, \(b.text.split(separator: "\n").count) lines) \(String(b.text.prefix(500)))\n"
            default: out += "[\(i)] \(b.text.replacingOccurrences(of: "\n", with: " "))\n"
            }
        }
        return out
    }

    /// Consecutive runs of blocks whose prompt fits in `maxCharacters` (for small context windows).
    public static func batches(_ blocks: [Block], maxCharacters: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0, size = 0
        for (i, b) in blocks.enumerated() {
            let cost = min(b.text.count, 500) + 8
            if size + cost > maxCharacters, i > start { out.append(start..<i); start = i; size = 0 }
            size += cost
        }
        if start < blocks.count { out.append(start..<blocks.count) }
        return out
    }

    /// Pages longer than this are cut for Gemini (the start of a page carries most of it).
    public static let maxGeminiCharacters = 90_000

    public static func geminiRequest(title: String?, blocks: [Block], length: Length) -> Data {
        var end = 0, size = 0
        while end < blocks.count, size < maxGeminiCharacters { size += min(blocks[end].text.count, 500) + 8; end += 1 }
        let shown = Array(blocks[..<end])
        let str: [String: Any] = ["type": "STRING"]
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "summary": str,
                "picks": ["type": "ARRAY", "items": [
                    "type": "OBJECT",
                    "properties": ["block": ["type": "INTEGER"], "why": str],
                    "required": ["block", "why"],
                ] as [String: Any]],
            ] as [String: Any],
            "required": ["summary", "picks"],
        ]
        return GeminiReview.body(system: instructions(budget(for: shown, length: length)),
                                 user: prompt(title: title, blocks: shown), schema: schema, temperature: 0.2)
    }

    /// The JSON object in a Gemini response.
    public static func json(fromGemini data: Data) -> [String: Any]? { GeminiReview.responseJSON(data) }

    /// A model's choice: block numbers, most important first, with reasons.
    public struct Picks: Equatable, Sendable {
        public var blocks: [Int]
        public var why: [Int: String]
        public var summary: String?

        public init(blocks: [Int], why: [Int: String] = [:], summary: String? = nil) {
            self.blocks = blocks
            self.why = why
            self.summary = summary
        }
    }

    /// Reads `{"summary": …, "picks": [{"block": n, "why": …}]}`. Numbers that aren't blocks of
    /// `range` are dropped; a heading picked stands for the block under it.
    public static func picks(from json: [String: Any], blocks: [Block], range: Range<Int>? = nil) -> Picks? {
        let range = range ?? blocks.indices
        var out = Picks(blocks: [])
        for p in json["picks"] as? [[String: Any]] ?? [] {
            guard var i = (p["block"] as? NSNumber)?.intValue, range.contains(i) else { continue }
            // A heading or formula picked stands for the paragraph next to it.
            if blocks[i].kind == .heading || blocks[i].kind == .formula {
                if i + 1 < range.upperBound, blocks[i + 1].kind == .paragraph || blocks[i + 1].kind == .listItem { i += 1 }
                else if blocks[i].kind == .formula, i > range.lowerBound, blocks[i - 1].kind == .paragraph { i -= 1 }
                else { continue }
            }
            guard !out.blocks.contains(i) else { continue }
            out.blocks.append(i)
            if let why = (p["why"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !why.isEmpty { out.why[i] = why }
        }
        let summary = (json["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        out.summary = summary?.isEmpty == false ? summary : nil
        return out.blocks.isEmpty ? nil : out
    }

    // MARK: Without a model

    /// HoverRead's own picker: each section's opening paragraph, the page's lead, and the paragraphs
    /// densest in the page's key terms. Most important first, like a model's picks.
    public static func heuristicPicks(_ blocks: [Block], title: String?, length: Length) -> Picks {
        let budget = Self.budget(for: blocks, length: length)
        let page = blocks.map(\.text).joined(separator: "\n\n")
        let terms = QuestionGenerator.findTerms(QuestionGenerator.parse(page), title: title.map(QuestionGenerator.cleanTitle) ?? "")
        var scored: [(index: Int, score: Double)] = []
        var sinceHeading = 0, seenBody = 0
        for (i, b) in blocks.enumerated() {
            if b.kind == .heading { sinceHeading = 0; continue }
            defer { sinceHeading += 1; seenBody += 1 }
            guard b.kind == .paragraph || b.kind == .listItem, b.words >= 8 else { continue }
            let sentences = QuestionGenerator.parse(b.text).sentences
            guard !sentences.isEmpty else { continue }
            let termScore = sentences.map { s in
                QuestionGenerator.bonus(s) + (s.spans.compactMap { terms[$0.key]?.score }.max() ?? 0)
            }.reduce(0, +) / Double(sentences.count)
            var score = termScore
            if sinceHeading == 0 { score += 1.5 }   // a section's first paragraph usually says what it's about
            if seenBody < 2 { score += 1 }          // the page's lead
            if b.words < 15 { score -= 1 }
            scored.append((i, score))
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        var picks = Picks(blocks: [])
        var words = 0
        for s in scored where picks.blocks.count < budget.blocks && words < budget.words {
            picks.blocks.append(s.index)
            words += blocks[s.index].words
        }
        return picks
    }

    // MARK: Result

    public struct Passage: Equatable, Sendable {
        /// The section heading above it, without `#` marks.
        public var heading: String?
        public var blocks: [Int]
        /// The blocks' own text, as on the page.
        public var text: String
        public var why: String?
    }

    public struct Result: Equatable, Sendable {
        public var passages: [Passage]
        public var summary: String?
        public var totalWords: Int
        public var pickedWords: Int
        /// What is read aloud and saved: each new section's heading, then its passages.
        public var text: String

        public var label: String {
            "Skim · \(passages.count) passage\(passages.count == 1 ? "" : "s"), \(pickedWords.formatted()) of \(totalWords.formatted()) words"
        }
    }

    /// Keeps picks within about 1.5× the word budget (most important first), puts them in page order,
    /// and joins neighbours into passages under their section heading.
    public static func assemble(_ blocks: [Block], picks: Picks, length: Length) -> Result {
        let budget = Self.budget(for: blocks, length: length)
        var kept: [Int] = []
        var words = 0
        for i in picks.blocks where blocks.indices.contains(i) && blocks[i].kind != .heading && blocks[i].kind != .formula && !kept.contains(i) {
            // A block longer than the whole skim (a big table) defeats the point of skimming.
            if blocks[i].words > max(80, budget.words) { continue }
            if !kept.isEmpty, words + blocks[i].words > budget.words * 3 / 2 { continue }
            kept.append(i)
            words += blocks[i].words
        }
        // A lead-in ("…along two axes:") brings the list or table it introduces (up to 8 items).
        for i in kept where blocks[i].text.hasSuffix(":") {
            var j = i + 1
            while j < blocks.count, j - i <= 8, blocks[j].kind == .listItem || (j == i + 1 && blocks[j].kind == .table),
                  blocks[j].words <= 120 {
                if !kept.contains(j) { kept.append(j); words += blocks[j].words }
                if blocks[j].kind == .table { break }
                j += 1
            }
        }
        // Formulas right after a kept block come with it (the voice skips them; notes keep them).
        for i in kept {
            var j = i + 1
            while j < blocks.count, blocks[j].kind == .formula, j - i <= 3 {
                if !kept.contains(j) { kept.append(j) }
                j += 1
            }
        }
        kept.sort()

        func heading(above i: Int) -> String? {
            blocks[..<i].last { $0.kind == .heading }?.plain
        }
        var passages: [Passage] = []
        for i in kept {
            if var last = passages.last, let end = last.blocks.last,
               blocks[(end + 1)..<i].allSatisfy({ $0.kind != .heading }) && i == end + 1 {
                last.blocks.append(i)
                last.text += (blocks[i].kind == .listItem && blocks[end].kind == .listItem ? "\n" : "\n\n") + blocks[i].text
                if last.why == nil { last.why = picks.why[i] }
                passages[passages.count - 1] = last
            } else {
                passages.append(Passage(heading: heading(above: i), blocks: [i], text: blocks[i].text, why: picks.why[i]))
            }
        }

        var parts: [String] = []
        var lastHeading: String?
        for p in passages {
            if let h = p.heading, h != lastHeading { parts.append("## " + h) }
            lastHeading = p.heading
            parts.append(p.text)
        }
        let total = blocks.filter { $0.kind != .heading && $0.kind != .formula }.reduce(0) { $0 + $1.words }
        return Result(passages: passages, summary: picks.summary, totalWords: total, pickedWords: words,
                      text: parts.joined(separator: "\n\n"))
    }

    /// The skim as a note: title, link, summary, then each passage quoted under its heading.
    public static func markdown(_ result: Result, title: String?, url: String?) -> String {
        var out = "# Skim: \(title ?? "Untitled")\n"
        if let url { out += "\n<\(url)>\n" }
        if let s = result.summary { out += "\n**In short:** \(s)\n" }
        var lastHeading: String?
        for p in result.passages {
            if let h = p.heading, h != lastHeading { out += "\n## \(h)\n" }
            lastHeading = p.heading
            out += "\n" + MathTeX.markdown(p.text).split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n"
            if let why = p.why { out += "\n*\(why)*\n" }
        }
        return out
    }
}
