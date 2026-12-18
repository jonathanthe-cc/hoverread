import Foundation

/// Concepts across your lessons and how they connect, built by Gemini from lesson summaries.
public struct KnowledgeGraph: Codable, Sendable, Equatable {
    public struct Link: Codable, Sendable, Equatable {
        public var name: String
        public var relation: String
        public init(name: String, relation: String) {
            self.name = name
            self.relation = relation
        }
    }

    public struct Concept: Codable, Sendable, Equatable {
        public var name: String
        public var description: String
        /// Indexes into the lesson list the graph was built from (see `lessonIDs`).
        public var lessons: [Int]
        public var related: [Link]
        public init(name: String, description: String, lessons: [Int], related: [Link]) {
            self.name = name
            self.description = description
            self.lessons = lessons
            self.related = related
        }
    }

    public var concepts: [Concept]
    /// The lessons in the order the graph's indexes refer to.
    public var lessonIDs: [UUID] = []
    public var built: Date?

    public init(concepts: [Concept], lessonIDs: [UUID] = [], built: Date? = nil) {
        self.concepts = concepts
        self.lessonIDs = lessonIDs
        self.built = built
    }

    /// Concept names for one lesson.
    public func concepts(for lesson: UUID) -> [String] {
        guard let i = lessonIDs.firstIndex(of: lesson) else { return [] }
        return concepts.filter { $0.lessons.contains(i) }.map(\.name)
    }
}

/// Markdown notes for an Obsidian vault: one per lesson, one per concept. HoverRead owns the part
/// above "## My notes"; whatever you write under that heading is kept on every sync. Files without
/// `hoverread: managed` in their front matter are never overwritten.
public enum ObsidianNote {
    public static let folder = "HoverRead"
    public static let conceptFolder = "Concepts"
    public static let myNotes = "## My notes"
    static let marker = "hoverread: managed"

    /// A name that is safe as a file name and as a [[wiki link]].
    public static func cleanName(_ s: String) -> String {
        let banned = CharacterSet(charactersIn: "\\/:*?\"<>|#^[]")
        let cleaned = s.unicodeScalars.map { banned.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return String(cleaned.prefix(120))
    }

    public static func lessonName(_ lesson: Lesson) -> String {
        let name = cleanName(lesson.displayTitle)
        return name.isEmpty ? "Lesson \(lesson.id.uuidString.prefix(8))" : name
    }

    /// Whether HoverRead may overwrite the file (it made it, or it doesn't exist).
    public static func isManaged(_ existing: String?) -> Bool {
        guard let existing else { return true }
        return existing.hasPrefix("---") && existing.prefix(600).contains(marker)
    }

    /// What you wrote under "## My notes" in the existing file, to carry over.
    static func preserved(_ existing: String?) -> String {
        guard let existing, let r = existing.range(of: "\n" + myNotes) else { return myNotes + "\n\n" }
        return String(existing[existing.index(after: r.lowerBound)...])
    }

    private static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private static func yaml(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func tag(_ s: String) -> String {
        let t = s.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return t.isEmpty || t.allSatisfy(\.isNumber) ? "" : t
    }

    public static func render(_ lesson: Lesson, concepts: [String], existing: String?) -> String {
        var out = "---\n\(marker)\n"
        out += "title: \(yaml(lesson.displayTitle))\n"
        if let url = lesson.url { out += "source: \(yaml(url))\n" }
        out += "app: \(yaml(lesson.appName))\n"
        out += "created: \(day(lesson.createdAt))\n"
        out += "next_review: \(day(lesson.schedule.due))\n"
        out += "reviews: \(lesson.history.count)\n"
        if let last = lesson.history.last { out += "last_score: \(Int((last.score * 100).rounded()))\n" }
        if let s = lesson.schedule.stability { out += "remembered_days: \(Int(s.rounded()))\n" }
        let tags = (["hoverread"] + concepts.map(tag)).filter { !$0.isEmpty }
        out += "tags: [\(Array(NSOrderedSet(array: tags)).compactMap { $0 as? String }.joined(separator: ", "))]\n"
        out += "---\n\n# \(lesson.displayTitle)\n\n"
        if let summary = lesson.summary, !summary.isEmpty {
            out += "> [!summary]\n> \(summary.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
        }
        var source: [String] = []
        if let url = lesson.url { source.append("[\(lesson.host ?? "page")](\(url))") }
        source.append("read in \(lesson.appName)")
        out += "**Source:** " + source.joined(separator: " · ") + "\n"
        if !concepts.isEmpty {
            out += "**Concepts:** " + concepts.map { "[[\(conceptFolder)/\($0)|\($0)]]" }.joined(separator: " · ") + "\n"
        }
        out += "\n"
        if let explain = lesson.questions.first(where: { $0.kind == .explain }), !explain.keyPoints.isEmpty {
            out += "## Key points\n\n" + explain.keyPoints.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
        }
        let cards = lesson.questions.filter { $0.kind != .explain }
        if !cards.isEmpty {
            out += "## Review cards\n\n"
            for q in cards {
                let prompt = q.prompt.replacingOccurrences(of: "\n", with: " ")
                out += "> [!question]- \(prompt)\n> **\(q.answer)**"
                if let link = lesson.link(to: q.quote) , q.quote != nil { out += " · [in context](\(link.absoluteString))" }
                out += "\n\n"
            }
        }
        return out + preserved(existing)
    }

    public static func renderConcept(_ c: KnowledgeGraph.Concept, lessons: [Lesson], existing: String?) -> String {
        var out = "---\n\(marker)\ntype: concept\ntags: [hoverread/concept]\n---\n\n# \(c.name)\n\n"
        if !c.description.isEmpty { out += c.description + "\n\n" }
        if !lessons.isEmpty {
            out += "## In your reading\n\n" + lessons.map { l in
                "- [[\(folder)/\(lessonName(l))|\(lessonName(l))]]" + (l.summary.map { " — " + String($0.prefix(140)) } ?? "")
            }.joined(separator: "\n") + "\n\n"
        }
        if !c.related.isEmpty {
            out += "## Related\n\n" + c.related.map { "- \($0.relation) [[\(conceptFolder)/\($0.name)|\($0.name)]]" }
                .joined(separator: "\n") + "\n\n"
        }
        return out + preserved(existing)
    }
}

/// A few sentences from your reading to recall each day, each with its key term blanked. Picked from
/// what you saved and the sentences your cards come from. The same all day, different tomorrow.
public enum DailyHighlights {
    public struct Passage: Sendable, Equatable {
        public var lessonID: UUID
        /// The sentence with `____` where the key term was.
        public var question: String
        public var answer: String
        /// The whole sentence, shown once you've tried.
        public var text: String
        /// The sentence as it is on the page, to link back to it. Nil if unknown.
        public var quote: String?
        public var title: String
    }

    /// Longer sentences don't fit a card, and the blank could be cut off.
    static let maxCharacters = 260

    /// Lessons due for review are left out: seeing their answers just before would spoil the review.
    public static func pick(from lessons: [Lesson], on date: Date, count: Int = 3, calendar: Calendar = .current) -> [Passage] {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        // Ordered by a hash of the day and the sentence, so finishing a review doesn't reshuffle the rest.
        let pool = lessons.filter { !$0.isDue(at: date) }.flatMap(passages)
            .map { (order: Stable.Random.first(seed: Stable.hash("\(day)|\($0.lessonID)|\($0.text)")), passage: $0) }
            .sorted { $0.order < $1.order }.map(\.passage)
        // One per lesson first, so a single long article doesn't fill the strip.
        var out: [Passage] = []
        var used = Set<UUID>()
        var seen = Set<String>() // the same sentence saved from two pages shows once
        for p in pool where out.count < count && !seen.contains(p.text) && used.insert(p.lessonID).inserted {
            out.append(p); seen.insert(p.text)
        }
        for p in pool where out.count < count && seen.insert(p.text).inserted { out.append(p) }
        return out
    }

    /// What a lesson can ask. Sentences where nothing can be blanked are left out.
    static func passages(from l: Lesson) -> [Passage] {
        func make(_ text: String, _ answer: String, quote: String?) -> Passage? {
            guard text.count <= maxCharacters, let question = blank(answer, in: text) else { return nil }
            return Passage(lessonID: l.id, question: question, answer: answer, text: text, quote: quote, title: l.displayTitle)
        }
        var out: [Passage] = []
        if l.savedByHand == true, l.text.count <= 420 {
            // Your own highlight: the first sentence that holds one of its key terms.
            let terms = l.questions.filter { $0.kind != .explain }.map(\.answer)
                + QuestionGenerator.digest(title: l.title, text: l.text).keyTerms
            var sentences: [String] = []
            l.text.enumerateSubstrings(in: l.text.startIndex..., options: .bySentences) { s, _, _, _ in
                if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
            }
            if let own = terms.lazy.compactMap({ t in sentences.lazy.compactMap { make($0, t, quote: $0) }.first }).first { out.append(own) }
        }
        for q in l.questions where q.kind != .explain {
            if let quote = q.quote, let p = make(quote, q.answer, quote: quote) {
                out.append(p)
            } else if q.kind == .cloze, let p = make(q.prompt.replacingOccurrences(of: ReviewQuestion.blank, with: q.answer), q.answer, quote: q.quote) {
                out.append(p)
            }
        }
        return out
    }

    /// The text with every mention of `term` blanked. Nil if it isn't there, or part of it would still show.
    public static func blank(_ term: String, in text: String) -> String? {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let pattern = try? NSRegularExpression(
            pattern: "(?<![\\p{L}\\p{N}_-])" + NSRegularExpression.escapedPattern(for: term) + "(?![\\p{L}\\p{N}_-])", options: .caseInsensitive)
        else { return nil }
        let out = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ReviewQuestion.blank)
        guard out != text, !ReviewQueue.gives(away: [term], title: out),
              !AnswerCheck.normalize(out.replacingOccurrences(of: ReviewQuestion.blank, with: "")).isEmpty else { return nil }
        return out
    }
}
