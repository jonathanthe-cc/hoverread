import Foundation

/// One question to Gemini about a passage, and its answer.
public struct NoteExchange: Codable, Equatable, Sendable {
    public var question: String
    public var answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

/// A passage you saved while reading, with where it came from and anything you asked Gemini about it.
public struct Note: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The text as selected. Shown and exported; Gemini gets this one.
    public var raw: String
    /// The smart-filtered text, as it would be spoken.
    public var filtered: String
    public var appName: String
    public var bundleID: String?
    public var windowTitle: String?
    public var pageTitle: String?
    public var url: String?
    public var created: Date
    public var updated: Date
    public var tags: [String]
    public var pinned: Bool
    public var exchanges: [NoteExchange]

    public init(id: UUID = UUID(), raw: String, filtered: String, appName: String, bundleID: String? = nil,
                windowTitle: String? = nil, pageTitle: String? = nil, url: String? = nil,
                created: Date = Date(), updated: Date? = nil, tags: [String] = [], pinned: Bool = false,
                exchanges: [NoteExchange] = []) {
        self.id = id
        self.raw = raw
        self.filtered = filtered
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.pageTitle = pageTitle
        self.url = url
        self.created = created
        self.updated = updated ?? created
        self.tags = tags
        self.pinned = pinned
        self.exchanges = exchanges
    }

    /// A one-line title: the first line of the passage, cut at a word near 80 characters.
    public var title: String {
        let first = raw.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let line = first.replacingOccurrences(of: #"^[#>*\-•\s]+"#, with: "", options: .regularExpression)
        guard line.count > 80 else { return line.isEmpty ? "Empty note" : line }
        let cut = line.prefix(80)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// A heading for the note: the page or window it came from, else its first line.
    public var heading: String {
        for t in [pageTitle, windowTitle] { if let t, !t.trimmingCharacters(in: .whitespaces).isEmpty { return t } }
        return title
    }

    /// Where it came from, for the list: "Safari · Flexbox guide".
    public var sourceLine: String {
        [appName, pageTitle ?? windowTitle].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    /// Tags as typed in a field: split on commas or spaces, `#` dropped, lowercased, no repeats.
    public static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Writes notes as Markdown: one note, a handful, or all of them.
public enum NoteMarkdown {
    public static func note(_ n: Note, heading: String = "##") -> String {
        var out = "\(heading) \(n.heading)\n\n"
        var meta: [String] = []
        if !n.appName.isEmpty { meta.append(n.appName) }
        meta.append(stamp.string(from: n.created))
        out += "*" + meta.joined(separator: " · ") + "*"
        if let url = n.url, !url.isEmpty { out += "  \n<\(url)>" }
        out += "\n"
        if !n.tags.isEmpty { out += "\n" + n.tags.map { "#\($0)" }.joined(separator: " ") + "\n" }
        out += "\n" + quote(MathTeX.markdown(n.raw)) + "\n"
        for e in n.exchanges {
            out += "\n**Q:** \(e.question.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
            out += e.answer.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }
        return out
    }

    /// A document with a title and each note as a section, in the order given.
    public static func document(_ notes: [Note], title: String = "HoverRead notes") -> String {
        "# \(title)\n\n" + notes.map { note($0) }.joined(separator: "\n---\n\n")
    }

    /// Quotes every line, keeping blank lines inside the quote.
    public static func quote(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
