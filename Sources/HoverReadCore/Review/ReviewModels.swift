import Foundation

/// The three kinds of review card.
public enum QuestionKind: String, Codable, Sendable, CaseIterable {
    /// Fill in the blank: a sentence with `____` where the key term was.
    case cloze
    /// Multiple choice: one correct option among plausible ones.
    case choice
    /// Describe in your own words, checked against key points.
    case explain
}

/// One review card. Fields that don't apply to a kind stay empty.
public struct ReviewQuestion: Codable, Sendable, Identifiable, Equatable {
    public static let blank = "____"

    public var id: UUID
    public var kind: QuestionKind
    /// cloze: the sentence with one `____`. choice and explain: the question.
    public var prompt: String
    /// cloze: the term that fills the blank. choice: the correct option. explain: a model answer.
    public var answer: String
    /// cloze: other answers that count as right (spellings, synonyms).
    public var accepted: [String]
    /// choice: all options, shuffled.
    public var options: [String]
    public var answerIndex: Int
    /// explain: what a good answer covers.
    public var keyPoints: [String]
    /// Shown on the back of the card: the source sentence, or why the answer is right.
    public var explanation: String
    /// A sentence copied exactly from the page, to link back to it (`#:~:text=`). Nil if unknown.
    public var quote: String?

    public init(id: UUID = UUID(), kind: QuestionKind, prompt: String, answer: String, accepted: [String] = [],
                options: [String] = [], answerIndex: Int = 0, keyPoints: [String] = [], explanation: String = "",
                quote: String? = nil) {
        self.id = id
        self.kind = kind
        self.prompt = prompt
        self.answer = answer
        self.accepted = accepted
        self.options = options
        self.answerIndex = answerIndex
        self.keyPoints = keyPoints
        self.explanation = explanation
        self.quote = quote
    }

    /// A card is usable when its parts agree: one blank, the answer among the options, and so on.
    public var isValid: Bool {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return false }
        switch kind {
        case .cloze:
            let a = AnswerCheck.normalize(answer)
            return p.components(separatedBy: Self.blank).count == 2 && !a.isEmpty
                && !(" " + AnswerCheck.normalize(p.replacingOccurrences(of: Self.blank, with: " ")) + " ").contains(" \(a) ")
        case .choice:
            let normalized = Set(options.map(AnswerCheck.normalize))
            return (3...5).contains(options.count) && normalized.count == options.count && !normalized.contains("")
                && options.indices.contains(answerIndex)
        case .explain:
            return !keyPoints.isEmpty
        }
    }
}

/// Where a lesson's cards came from.
public enum QuestionSource: String, Codable, Sendable {
    /// Picked from the page by rules (`QuestionGenerator`).
    case onDevice
    /// Written by Apple's on-device language model.
    case apple
    case gemini
}

/// One finished review of a lesson.
public struct ReviewResult: Codable, Sendable, Equatable {
    public var date: Date
    /// 0...1: the share of cards answered right (own-words answers count by how much they covered).
    public var score: Double

    public init(date: Date, score: Double) {
        self.date = date
        self.score = score
    }
}

/// What to review: a web page, a section of one, or a passage you added.
public struct Lesson: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    /// Identifies the source, so reading the same page again doesn't make a second lesson.
    public var key: String
    public var title: String
    public var section: String?
    public var url: String?
    public var appName: String
    /// The text the cards were made from (an article as HoverRead reads it, or a passage).
    public var text: String
    public var createdAt: Date
    public var questions: [ReviewQuestion]
    public var questionSource: QuestionSource
    public var schedule: ReviewSchedule
    public var history: [ReviewResult]
    /// Two or three sentences on what the page says.
    public var summary: String?
    /// True when you saved it yourself with the cards button (a highlight), not by listening.
    public var savedByHand: Bool?

    public init(id: UUID = UUID(), key: String, title: String, section: String? = nil, url: String? = nil,
                appName: String, text: String, createdAt: Date, questions: [ReviewQuestion] = [],
                questionSource: QuestionSource = .onDevice) {
        self.id = id
        self.key = key
        self.title = title
        self.section = section
        self.url = url
        self.appName = appName
        self.text = text
        self.createdAt = createdAt
        self.questions = questions
        self.questionSource = questionSource
        self.schedule = ReviewSchedule(createdAt: createdAt)
        self.history = []
    }

    public var displayTitle: String { section.map { "\(title) — \($0)" } ?? title }

    /// The site, for web pages: "developer.mozilla.org".
    public var host: String? { url.flatMap { URL(string: $0)?.host() }.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }

    public func isDue(at now: Date) -> Bool { !questions.isEmpty && schedule.due <= now }

    /// The page, scrolled to `quote` and highlighted by the browser (a text fragment link).
    public func link(to quote: String?) -> URL? {
        guard let url, var parts = URLComponents(string: url), parts.host != nil else { return nil }
        parts.fragment = nil
        guard var base = parts.string else { return nil }
        if let quote, let fragment = TextFragment.directive(for: quote) { base += "#:~:text=" + fragment }
        return URL(string: base)
    }

    /// Identifies a source: the page URL (without the #fragment) plus the section, else the app and title.
    public static func key(url: String?, section: String?, appName: String, title: String, text: String) -> String {
        if let url, var parts = URLComponents(string: url), parts.host != nil {
            parts.fragment = nil
            return (parts.string ?? url) + (section.map { "#§" + $0 } ?? "")
        }
        let digest = Stable.hash(AnswerCheck.normalize(String(text.prefix(4000))))
        return "\(appName)|\(title)|\(String(digest, radix: 16))"
    }
}

/// Spaced repetition with FSRS-5 (Free Spaced Repetition Scheduler), the model Anki and many
/// newer apps use: each lesson keeps a memory *stability* (days until recall drops to 90%) and a
/// *difficulty* (1–10). A review's grade updates both, and the next review is due when recall is
/// predicted to fall to the target retention. Easy lessons spread out fast; hard ones come back soon.
public struct ReviewSchedule: Codable, Sendable, Equatable {
    /// FSRS-5 default parameters.
    public static let w: [Double] = [0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192,
                                     1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621]
    public static let retention = 0.9
    static let decay = -0.5
    static let factor = 19.0 / 81.0
    public static let maximumDays = 365.0

    /// The four FSRS grades, from a lesson's score.
    public enum Grade: Int, Sendable { case again = 1, hard, good, easy }

    public var due: Date
    /// Days until recall drops to 90%. Nil before the first review.
    public var stability: Double?
    public var difficulty: Double?
    public var lastReview: Date?
    public var reviews: Int?
    public var lapses: Int?
    /// Good reviews in a row (for the progress dots).
    public var step: Int

    public init(createdAt: Date) {
        step = 0
        due = createdAt.addingTimeInterval(86_400) // first review: the next day, after sleep
    }

    public var isMastered: Bool { (stability ?? 0) >= 90 }

    /// Memory strength in five steps (remembered for 3, 7, 21, 45, 90+ days), for the progress dots.
    public static let strengthSteps: [Double] = [3, 7, 21, 45, 90]
    public var strength: Int {
        guard let s = stability else { return 0 }
        return Self.strengthSteps.filter { s >= $0 * 0.95 }.count
    }

    /// ≥ 95 % easy (good on a first review), ≥ 80 % good, ≥ 50 % hard, below that forgotten.
    public static func grade(score: Double, firstReview: Bool) -> Grade {
        if score < 0.5 { return .again }
        if score < 0.8 { return .hard }
        if score < 0.95 || firstReview { return .good }
        return .easy
    }

    /// Predicted chance of recalling after `days` with stability `s`.
    public static func retrievability(days: Double, stability s: Double) -> Double {
        pow(1 + factor * days / s, decay)
    }

    /// Days until recall falls to the target retention.
    public static func interval(stability s: Double) -> Double {
        let days = s / factor * (pow(retention, 1 / decay) - 1)
        return min(maximumDays, max(1, days.rounded()))
    }

    public mutating func record(score: Double, at now: Date) {
        let w = Self.w
        let g = Self.grade(score: score, firstReview: stability == nil)
        let G = Double(g.rawValue)
        func initialDifficulty(_ G: Double) -> Double { w[4] - exp(w[5] * (G - 1)) + 1 }
        func clampD(_ d: Double) -> Double { min(10, max(1, d)) }

        if let s = stability, let d = difficulty, let last = lastReview {
            let days = max(0, now.timeIntervalSince(last) / 86_400)
            let r = Self.retrievability(days: days, stability: s)
            var next: Double
            if days < 1 {
                // Same-day review (practising early): a small nudge only.
                next = min(s * exp(w[17] * (G - 3 + w[18])), s * 1.5)
            } else if g == .again {
                next = w[11] * pow(d, -w[12]) * (pow(s + 1, w[13]) - 1) * exp(w[14] * (1 - r))
                next = min(next, s)
            } else {
                let hard = g == .hard ? w[15] : 1, easy = g == .easy ? w[16] : 1
                next = s * (exp(w[8]) * (11 - d) * pow(s, -w[9]) * (exp(w[10] * (1 - r)) - 1) * hard * easy + 1)
            }
            let delta = -w[6] * (G - 3)
            let moved = d + delta * (10 - d) / 9
            difficulty = clampD(w[7] * initialDifficulty(4) + (1 - w[7]) * moved)
            stability = max(0.1, next)
        } else {
            stability = w[g.rawValue - 1]
            difficulty = clampD(initialDifficulty(G))
        }
        lastReview = now
        reviews = (reviews ?? 0) + 1
        if g == .again { lapses = (lapses ?? 0) + 1; step = 0 } else if g != .hard { step += 1 }
        var days = Self.interval(stability: stability!)
        // Relearning step: something just forgotten comes back within two days, whatever its history.
        if g == .again { days = min(days, 2) }
        due = now.addingTimeInterval(days * 86_400)
    }
}

/// Text fragment links (`https://page#:~:text=start,end`), which Safari and Chromium browsers
/// open scrolled to that text with it highlighted.
public enum TextFragment {
    public static func directive(for quote: String) -> String? {
        let words = quote.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?;:"))
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        if words.count <= 8 { return encode(words.joined(separator: " ")) }
        return encode(words.prefix(4).joined(separator: " ")) + "," + encode(words.suffix(4).joined(separator: " "))
    }

    /// Percent-encoding, plus the characters the directive itself uses (`-`, `,`, `&`).
    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "-,&#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Hashing and shuffling that give the same result on every run (Swift's `Hasher` is seeded per process).
public enum Stable {
    public static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return h
    }

    public struct Random: RandomNumberGenerator {
        var state: UInt64
        public init(seed: UInt64) { state = seed }
        /// One well-spread value for a seed.
        static func first(seed: UInt64) -> UInt64 { var r = Random(seed: seed); return r.next() }
        public mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }
}
