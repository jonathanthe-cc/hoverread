import Foundation

/// A practice session: due exercises, mixed so that no two in a row share a concept or kind (L3.1, R4.6).
public struct SessionPlan: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Hashable {
        public var exercise: UUID
        public var kind: ExerciseKind
        public var concept: String
        public var area: String

        public init(exercise: UUID, kind: ExerciseKind, concept: String, area: String) {
            self.exercise = exercise
            self.kind = kind
            self.concept = concept
            self.area = area
        }
    }

    public var items: [Item]
    /// Said at the start when the session is short on purpose (L3.3).
    public var note: String?

    public static let lengths = [10, 20, 30]

    /// What is due now, as session items: the coding exercise, and the why-question on its own schedule.
    public static func dueItems(_ exercises: [PracticeExercise], at now: Date) -> [Item] {
        exercises.flatMap { ex -> [Item] in
            guard let spec = ex.spec, ex.isReady else { return [] }
            var out: [Item] = []
            if ex.isDue(at: now) { out.append(Item(exercise: ex.id, kind: ex.nextKind, concept: spec.concept, area: spec.area)) }
            if ex.explainDue(at: now), !ex.isNew { out.append(Item(exercise: ex.id, kind: .explain, concept: spec.concept, area: spec.area)) }
            return out
        }
    }

    /// Builds a session of about `minutes` from what is due.
    /// - focus: an area to favour ("pandas"); other areas still make up at least one item in three (L3.3).
    /// - Recall without code comes first when one is due (L1.3); new exercises come after reviews.
    public static func build(from due: [Item], minutes: Int, focus: String? = nil, newIDs: Set<UUID> = []) -> SessionPlan {
        var pool = due
        // Reviews before first meetings, then by a stable order so the plan doesn't jump around between openings.
        pool.sort { a, b in
            let an = newIDs.contains(a.exercise), bn = newIDs.contains(b.exercise)
            if an != bn { return !an }
            return Stable.hash(a.exercise.uuidString + a.kind.rawValue) < Stable.hash(b.exercise.uuidString + b.kind.rawValue)
        }
        var chosen: [Item] = []
        var total = 0.0
        func fits(_ i: Item) -> Bool { total + i.kind.minutes <= Double(minutes) || chosen.isEmpty }
        // At most one item per exercise in a session.
        func usable(_ i: Item) -> Bool { !chosen.contains { $0.exercise == i.exercise } && fits(i) }

        if let recall = pool.first(where: { $0.kind == .explain && usable($0) }) {
            chosen.append(recall); total += recall.kind.minutes
        }
        while let next = pick(from: pool.filter(usable), after: chosen, focus: focus) {
            chosen.append(next)
            total += next.kind.minutes
        }
        let concepts = Set(chosen.map(\.concept)).count
        var note: String?
        if chosen.isEmpty { note = "Nothing is due. Come back when something is: practising early counts for little." }
        else if concepts < 3 { note = concepts == 1 ? "Only one concept is due, so this session is short." : "Only \(concepts) concepts are due, so this session is short." }
        return SessionPlan(items: chosen, note: note)
    }

    /// The next item: a different concept and kind from the last one, close in area when that's possible
    /// (similar tools side by side are easier to tell apart, L3.1), and keeping one in three outside the focus.
    static func pick(from pool: [Item], after chosen: [Item], focus: String?) -> Item? {
        guard !pool.isEmpty else { return nil }
        let last = chosen.last
        var candidates = pool.filter { $0.concept != last?.concept }
        if candidates.isEmpty { return chosen.isEmpty ? pool.first : nil }
        let sameKind = candidates.filter { $0.kind != last?.kind }
        if !sameKind.isEmpty { candidates = sameKind }
        if let focus {
            let recent = chosen.suffix(2)
            let wantOther = recent.count == 2 && recent.allSatisfy { $0.area == focus }
            let preferred = candidates.filter { wantOther ? $0.area != focus : $0.area == focus }
            if !preferred.isEmpty { candidates = preferred }
        }
        if let last {
            let near = candidates.filter { $0.area == last.area }
            if !near.isEmpty { return near.first }
        }
        return candidates.first
    }
}

/// The three questions at the end of a session (L6.1), next to what happened.
public struct PracticeReflection: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var date: Date
    /// "practice" or "review".
    public var source: String
    public var wentWell: String
    public var didnt: String
    public var change: String
    public var solved: Int
    public var attempted: Int
    public var helped: Int
    public var sureButWrong: Int

    public init(date: Date, source: String, wentWell: String = "", didnt: String = "", change: String = "",
                solved: Int = 0, attempted: Int = 0, helped: Int = 0, sureButWrong: Int = 0) {
        self.date = date
        self.source = source
        self.wentWell = wentWell
        self.didnt = didnt
        self.change = change
        self.solved = solved
        self.attempted = attempted
        self.helped = helped
        self.sureButWrong = sureButWrong
    }

    public var isEmpty: Bool { [wentWell, didnt, change].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    /// The reflection as a note's text: the facts, then the three answers that were given.
    public var noteText: String {
        var lines = ["\(source == "review" ? "Review" : "Practice") session: solved \(solved) of \(attempted), needed help on \(helped), sure but wrong on \(sureButWrong)."]
        for (q, a) in [("What went well?", wentWell), ("What didn't?", didnt), ("What will I change next time?", change)] {
            let t = a.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { lines.append("\n\(q)\n\(t)") }
        }
        return lines.joined(separator: "\n")
    }

    /// The line the next session opens with (L6.2).
    public static func lastChange(_ all: [PracticeReflection]) -> String? {
        all.sorted { $0.date < $1.date }.last { !$0.change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }?.change
    }
}

/// How well confidence matches results (L7.4).
public enum Calibration {
    public struct Line: Equatable, Sendable {
        public var confidence: Confidence
        public var right: Int
        public var total: Int
    }

    public static let minimumAnswers = 10

    /// Per confidence level, how often the first try was right. Empty until there are enough answers.
    public static func lines(_ attempts: [PracticeAttempt]) -> [Line] {
        let rated = attempts.compactMap { a -> (Confidence, Bool)? in
            guard let c = a.confidence, let r = a.firstTryRight else { return nil }
            return (c, r)
        }
        guard rated.count >= minimumAnswers else { return [] }
        return Confidence.allCases.reversed().compactMap { c in
            let these = rated.filter { $0.0 == c }
            return these.isEmpty ? nil : Line(confidence: c, right: these.filter(\.1).count, total: these.count)
        }
    }

    public static func sentence(_ l: Line) -> String {
        "When you said \(l.confidence.label), you were right \(l.right) of \(l.total) times."
    }
}

/// "Explain my mistake" (R4.5): a nudge from the failing output, never the solution. Counts as a hint.
public enum PracticeMistake {
    static let system = """
    A learner's code fails some tests. Give ONE short nudge (at most 3 sentences) that helps them find the mistake \
    themselves: point at what the failing output shows and which part of their code to look at again. \
    Never write the corrected code or any line of a solution, never give the fix, and don't name a function or method \
    they should use instead. Plain words, kind, specific to their code.
    """

    public static func request(spec: PracticeSpec, code: String, failures: String, model: String) -> Data {
        let user = """
        Task: \(spec.task)

        Their code (\(spec.language.name)):
        \(String(code.prefix(6000)))

        What the tests said:
        \(String(failures.prefix(4000)))
        """
        var config: [String: Any] = ["temperature": 0.3, "maxOutputTokens": 512]
        if model.hasPrefix("gemini-3") { config["thinkingConfig"] = ["thinkingLevel": "low"] }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": user]]]],
            "generationConfig": config,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// What the tests said, for the request: failing tests and errors only.
    public static func failures(_ r: RunResult) -> String {
        var lines = r.buildErrors.map { "Error" + ($0.line.map { " on line \($0)" } ?? "") + ": " + $0.message }
        if let stop = r.stop { lines.append("The run stopped: \(stop.rawValue)") }
        for t in r.tests where !t.passed {
            lines.append(t.error.map { "\(t.name): error" + (t.line.map { " on line \($0)" } ?? "") + ": \($0)" }
                         ?? "\(t.name): expected \(t.expected), got \(t.actual)")
        }
        return lines.joined(separator: "\n")
    }
}

extension PracticeWriter {
    /// The passage for a harder variant (R2.3): the original, plus what was solved, so the model raises the bar.
    public static func harderPassage(original: String, solved spec: PracticeSpec) -> String {
        """
        \(original)

        [The reader has already solved an exercise on \(spec.concept) from this passage, difficulty \(spec.difficulty):
        "\(spec.title)": \(spec.task)
        Write a harder one on the same concept: a different situation, a less obvious use of it, more edge cases, \
        difficulty \(min(5, spec.difficulty + 1)). Keep the concept exactly "\(spec.concept)".]
        """
    }
}
