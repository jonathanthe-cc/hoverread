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

    public init(id: UUID = UUID(), kind: QuestionKind, prompt: String, answer: String, accepted: [String] = [],
                options: [String] = [], answerIndex: Int = 0, keyPoints: [String] = [], explanation: String = "") {
        self.id = id
        self.kind = kind
        self.prompt = prompt
        self.answer = answer
        self.accepted = accepted
        self.options = options
        self.answerIndex = answerIndex
        self.keyPoints = keyPoints
        self.explanation = explanation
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
    case onDevice, gemini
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

/// Spaced repetition: each good review roughly doubles the wait; a poor one starts over.
public struct ReviewSchedule: Codable, Sendable, Equatable {
    /// Days to wait after reaching each step.
    public static let intervals: [Double] = [1, 3, 7, 16, 35, 90]
    public static let passing = 0.8
    public static let partial = 0.5

    /// Good reviews in a row (capped at the last interval).
    public var step: Int
    public var due: Date

    public init(createdAt: Date) {
        step = 0
        due = createdAt.addingTimeInterval(Self.intervals[0] * 86_400)
    }

    public var isMastered: Bool { step >= Self.intervals.count - 1 }
    public var nextInterval: Double { Self.intervals[min(step, Self.intervals.count - 1)] }

    /// ≥ 80 %: move up a step. 50–80 %: same wait again. Below 50 %: back to tomorrow.
    public mutating func record(score: Double, at now: Date) {
        if score >= Self.passing {
            step = min(step + 1, Self.intervals.count - 1)
        } else if score < Self.partial {
            step = 0
        }
        due = now.addingTimeInterval(nextInterval * 86_400)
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
        public mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }
}
