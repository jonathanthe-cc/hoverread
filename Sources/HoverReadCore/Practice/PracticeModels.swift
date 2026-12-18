import Foundation

/// How sure you were before the first run (L7.1).
public enum Confidence: Int, Codable, Sendable, CaseIterable {
    case guessing = 1, fairlySure, sure
    public var label: String { ["Guessing", "Fairly sure", "Sure"][rawValue - 1] }
}

/// What an attempt asks of you (R2.3). Each has its own schedule per exercise (R5.3).
public enum ExerciseKind: String, Codable, Sendable, CaseIterable {
    /// The function from its signature (L5.1).
    case scratch
    /// The reference with one of the spec's blanks taken out (L5.3).
    case completion
    /// The reference with a real mistake in it: make the tests pass.
    case debugging
    /// What does this call return? Options come from running the reference and its bugs.
    case tracing
    /// The exercise's why-question, answered from memory without code (L1.3).
    case explain

    public var label: String {
        switch self {
        case .scratch: "Write"
        case .completion: "Complete"
        case .debugging: "Debug"
        case .tracing: "Trace"
        case .explain: "Explain"
        }
    }
    /// Rough minutes, for fitting a session into its length.
    public var minutes: Double {
        switch self {
        case .scratch: 6
        case .completion: 4
        case .debugging: 5
        case .tracing: 2
        case .explain: 2
        }
    }
    /// Kinds where you write or fix code and run tests.
    public var runsCode: Bool { self == .scratch || self == .completion || self == .debugging }
}

/// A multiple-choice question for tracing: one call, the right return value, and wrong values that buggy versions really return.
public struct TraceQuestion: Codable, Sendable, Equatable {
    public var call: String
    public var options: [String]
    public var answer: Int

    public init(call: String, options: [String], answer: Int) {
        self.call = call
        self.options = options
        self.answer = answer
    }

    /// Picks the test whose buggy outputs give the most distinct wrong options, and shuffles them by `seed`.
    /// `outputs[test]` is the reference's value; `bugOutputs[test]` the values of each bug. Nil without 2 wrong options.
    public static func make(calls: [String], outputs: [String?], bugOutputs: [[String?]], seed: UInt64) -> TraceQuestion? {
        var best: (call: String, right: String, wrong: [String])?
        for (i, call) in calls.enumerated() where i < outputs.count {
            guard let right = outputs[i], right.count <= 200 else { continue }
            var wrong: [String] = []
            for b in bugOutputs where i < b.count { if let v = b[i], v != right, !wrong.contains(v), v.count <= 200 { wrong.append(v) } }
            if wrong.count > (best?.wrong.count ?? 1) { best = (call, right, wrong) }
        }
        guard let best else { return nil }
        var rng = Stable.Random(seed: seed)
        let options = ([best.right] + best.wrong.prefix(3)).shuffled(using: &rng)
        return TraceQuestion(call: best.call, options: options, answer: options.firstIndex(of: best.right)!)
    }
}

/// One go at an exercise, from opening it to closing it.
public struct PracticeAttempt: Codable, Sendable, Identifiable, Equatable {
    public struct Run: Codable, Sendable, Equatable {
        public var at: Date
        public var passed: Int
        public var total: Int
        /// It didn't build, or stopped (time, memory).
        public var broke: Bool

        public init(at: Date, passed: Int, total: Int, broke: Bool) {
            self.at = at
            self.passed = passed
            self.total = total
            self.broke = broke
        }

        public var allPassed: Bool { !broke && total > 0 && passed == total }
        public var share: Double { total == 0 || broke ? 0 : Double(passed) / Double(total) }
    }

    public var id = UUID()
    public var startedAt: Date
    public var kind: ExerciseKind
    /// Which blank, for completion.
    public var blank: Int?
    /// Which bug, for debugging.
    public var bug: Int?
    /// For tracing: the question and what you chose.
    public var trace: TraceQuestion?
    public var choice: Int?
    /// Asked "Explain my mistake" (R4.5): counts as a hint.
    public var explained = 0
    /// Seeds for the random cases: new data on every attempt (R2.4).
    public var seeds: [Int]
    public var confidence: Confidence?
    public var runs: [Run] = []
    /// Hints opened, 0–3.
    public var hints = 0
    public var peeked = false
    /// "I have no idea…": a line about what you'd try, which also unlocks help (L5.2).
    public var plan: String?
    public var teacherQuestions = 0
    public var shownSolution = false
    /// After "Show solution": written again from memory (L5.4).
    public var rewrote = false
    public var code = ""
    public var elaboration: String?
    public var elaborationScore: Double?
    public var elaborationSkipped = false
    /// False when the answer passed without the concept's key call.
    public var usedConcept: Bool?
    public var finishedAt: Date?
    /// Counted towards the schedule (not on the day of the first meeting, L2.1).
    public var scheduled = false
    public var score: Double?

    public init(startedAt: Date, kind: ExerciseKind, blank: Int? = nil, seeds: [Int]) {
        self.startedAt = startedAt
        self.kind = kind
        self.blank = blank
        self.seeds = seeds
    }

    public var solved: Bool {
        switch kind {
        case .tracing: return choice != nil && choice == trace?.answer
        case .explain: return (elaborationScore ?? 0) >= 0.6
        default: return !shownSolution && runs.contains(where: \.allPassed)
        }
    }
    /// Help is open after a real try: one run, or a line of what you'd attempt (L5.2).
    public var helpUnlocked: Bool { !runs.isEmpty || !(plan ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    public var failedRuns: Int { runs.filter { !$0.allPassed }.count }
    /// Sure, and the first run failed (L7.2).
    public var sureButWrong: Bool { confidence == .sure && firstTryRight == false }
    /// Whether the first try was right: the first run passed, the first choice was right. Nil before trying.
    public var firstTryRight: Bool? {
        switch kind {
        case .tracing: return choice.map { $0 == trace?.answer }
        case .explain: return elaborationScore.map { $0 >= 0.6 }
        default: return runs.first.map(\.allPassed)
        }
    }
    /// Hints, peeks and "Explain my mistake", which lower the score (R5.2).
    public var helpUsed: Int { hints + (peeked ? 1 : 0) + explained }

    /// R5.2: the share of tests passed on the first run, or 0.75 if it only passes later;
    /// minus 20% per hint or peek. A shown solution scores 0.
    public var computedScore: Double {
        if kind == .tracing { return solved ? 1 : 0 }
        if kind == .explain { return elaborationScore ?? 0 }
        guard !shownSolution, let first = runs.first else { return 0 }
        var s = first.allPassed ? 1 : solved ? max(first.share, 0.75) : first.share
        s *= max(0, 1 - 0.2 * Double(helpUsed))
        return min(1, max(0, s))
    }
}

/// A practice exercise: the passage it came from, the checked spec, and every attempt at it.
public struct PracticeExercise: Codable, Sendable, Identifiable, Equatable {
    public enum State: Codable, Sendable, Equatable {
        /// Gemini is writing it.
        case making
        case ready
        /// Couldn't be made: why, in words for the reader.
        case failed(String)
    }

    public var id = UUID()
    public var createdAt: Date
    public var state: State
    public var passage: String
    public var sourceTitle: String?
    public var sourceURL: String?
    public var spec: PracticeSpec?
    /// Blanks whose blanked version fails (from `SpecCheck`), for completion.
    public var goodBlanks: [Int] = []
    /// Bugs the tests catch (from `SpecCheck`), for debugging and tracing.
    public var goodBugs: [Int] = []
    /// The rung of the ladder (R5.4): 0 from scratch, 1 tracing or debugging, 2 from scratch with new data, 3 harder variant.
    public var level = 0
    /// Successes in a row, each on a different day, at this level.
    public var streak = 0
    public var lastSuccess: Date?
    /// One schedule per activity (R5.3), for the why-question and for the skills each kind trains.
    public var activities: [ExerciseKind: ReviewSchedule] = [:]
    /// Made as a harder version of another exercise.
    public var variantOf: UUID?
    /// A harder variant has been asked for, so it isn't asked for twice.
    public var harderRequested = false
    /// When you first tried it. Nil until then.
    public var firstMet: Date?
    /// Nil until the first meeting; the first scheduled try is the next day (L2.1).
    public var schedule: ReviewSchedule?
    public var attempts: [PracticeAttempt] = []
    /// Reported as bad: hidden, kept for prompt tuning (R2.5).
    public var reported = false

    public init(createdAt: Date, passage: String, sourceTitle: String? = nil, sourceURL: String? = nil) {
        self.createdAt = createdAt
        state = .making
        self.passage = passage
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
    }

    public var isReady: Bool { state == .ready && spec != nil && !reported }
    /// Not met yet, or its next try is due.
    public func isDue(at now: Date) -> Bool {
        guard isReady else { return false }
        guard let schedule else { return true }
        return schedule.due <= now
    }
    public var isNew: Bool { firstMet == nil }

    public static let maxLevel = 3

    /// What the next coding attempt asks (R5.4): completion after a try that wasn't solved, when a blank works;
    /// otherwise by level, alternating tracing and debugging on level 1.
    public var nextKind: ExerciseKind {
        let done = attempts.filter { $0.finishedAt != nil && $0.kind != .explain }
        if let last = done.last, !last.solved, !goodBlanks.isEmpty, last.kind != .completion { return .completion }
        guard level == 1, goodBugs.count >= 1 else { return .scratch }
        let lastWasTrace = done.last?.kind == .tracing
        return lastWasTrace || goodBugs.count < 2 ? .debugging : .tracing
    }

    /// The why-question is due on its own schedule once it has been asked (L4.3, R5.3).
    public func explainDue(at now: Date) -> Bool {
        guard isReady, let s = activities[.explain] else { return false }
        return s.due <= now
    }

    /// Seeds no earlier attempt used, so the random data is new (R2.4).
    public var nextSeeds: [Int] {
        let n = attempts.count
        return [101 + 2 * n, 102 + 2 * n]
    }

    public func newAttempt(at now: Date, kind: ExerciseKind? = nil) -> PracticeAttempt {
        let kind = kind ?? nextKind
        var a = PracticeAttempt(startedAt: now, kind: kind, seeds: nextSeeds)
        if kind == .completion, !goodBlanks.isEmpty { a.blank = goodBlanks[attempts.count % goodBlanks.count] }
        if kind == .debugging, !goodBugs.isEmpty { a.bug = goodBugs[attempts.count % goodBugs.count] }
        return a
    }

    /// What the editor starts with: never your earlier solution (L1.2).
    public func startingCode(for a: PracticeAttempt) -> String {
        guard let spec else { return "" }
        if a.kind == .completion, let b = a.blank, let code = spec.blanked(b) { return code }
        if a.kind == .debugging, let b = a.bug, let code = spec.withBug(b) { return code }
        return spec.starter
    }

    /// What finishing an attempt did to the schedule, in words (L2.2).
    public enum Outcome: Equatable, Sendable {
        /// The day you met it: logged, counting starts with the next day's try.
        case firstDay(due: Date)
        /// Less than a day after the last counted try: a small nudge only.
        case tooSoon(due: Date)
        case scheduled(due: Date, score: Double)
    }

    /// Records a finished attempt and moves the schedules and the level (L2.1, R5.2, R5.3, R5.4).
    @discardableResult
    public mutating func finish(_ attempt: PracticeAttempt, at now: Date, calendar: Calendar = .current) -> Outcome {
        var a = attempt
        a.finishedAt = now
        a.score = a.computedScore
        if a.kind == .explain {
            // Recall without code: only its own schedule moves.
            var s = activities[.explain] ?? ReviewSchedule(createdAt: now)
            let tooSoon = s.lastReview.map { now.timeIntervalSince($0) < 86_400 } ?? false
            s.record(score: a.score!, at: now)
            activities[.explain] = s
            a.scheduled = true
            attempts.append(a)
            return tooSoon ? .tooSoon(due: s.due) : .scheduled(due: s.due, score: a.score!)
        }
        // The why-question asked after passing comes back on its own (skipped: tomorrow).
        if a.elaborationScore != nil || a.elaborationSkipped {
            var s = activities[.explain] ?? ReviewSchedule(createdAt: calendar.startOfDay(for: now))
            if let score = a.elaborationScore, !calendar.isDate(a.startedAt, inSameDayAs: firstMet ?? a.startedAt) { s.record(score: score, at: now) }
            activities[.explain] = s
        }
        let first = firstMet ?? a.startedAt
        if firstMet == nil { firstMet = first }
        if schedule == nil { schedule = ReviewSchedule(createdAt: calendar.startOfDay(for: first)) }
        defer { attempts.append(a) }
        if calendar.isDate(a.startedAt, inSameDayAs: first) {
            a.scheduled = false
            return .firstDay(due: schedule!.due)
        }
        let tooSoon = schedule!.lastReview.map { now.timeIntervalSince($0) < 86_400 } ?? false
        a.scheduled = true
        schedule!.record(score: a.score!, at: now)
        var own = activities[a.kind] ?? ReviewSchedule(createdAt: now)
        own.record(score: a.score!, at: now)
        activities[a.kind] = own
        // Two successes in a row, a day or more apart, move up; a failure moves down (R5.4).
        if a.solved && a.helpUsed == 0 && !tooSoon {
            if lastSuccess.map({ !calendar.isDate($0, inSameDayAs: now) }) ?? true { streak += 1 }
            lastSuccess = now
            if streak >= 2 { level = min(Self.maxLevel, level + 1); streak = 0 }
        } else if !a.solved {
            level = max(0, level - 1)
            streak = 0
        }
        if a.sureButWrong {
            // Sure but wrong: back sooner, at least a day away (R5.3).
            let gap = schedule!.due.timeIntervalSince(now)
            schedule!.due = now.addingTimeInterval(max(86_400, gap / 2))
        }
        return tooSoon ? .tooSoon(due: schedule!.due) : .scheduled(due: schedule!.due, score: a.score!)
    }
}

// MARK: - Checks on answers and passages

extension PracticeSpec {
    /// What carries the concept in each blank: a keyword like `defer`, else the first called name
    /// (`groupby`, `Add`) that isn't the function itself or an everyday builtin.
    public func keyNames(blanks indices: [Int]) -> [String] {
        let common: Set<String> = ["print", "len", "range", "append", "make", "int", "str", "float", "list", "dict", "set", "tuple",
                                   "min", "max", "sum", "sorted", "enumerate", "zip", "new", "string", "fmt", "Println", "Sprintf", "Errorf",
                                   "isinstance", "bool", "round", "abs", "map", "filter", "panic"]
        // Keywords that are the concept themselves (`defer`, `go func`, `range`, `match`).
        let keywords = language == .go ? ["defer", "go", "select", "range", "chan"] : ["match", "yield", "with", "lambda", "await", "async"]
        let pattern = try! NSRegularExpression(pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)\s*\("#)
        var out: [String] = []
        for i in indices where blanks.indices.contains(i) {
            let text = blanks[i]
            let ns = text as NSString
            if let k = keywords.first(where: { text.range(of: #"(?<![A-Za-z0-9_.])"# + $0 + #"(?![A-Za-z0-9_])"#, options: .regularExpression) != nil }) {
                out.append(k)
                continue
            }
            for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: m.range(at: 1))
                if name != function && !common.contains(name) && name.count > 1 { out.append(name); break }
            }
        }
        return Array(Set(out)).sorted()
    }

    /// Whether a passing answer used the concept: it contains one of the blanks' key names.
    /// Nil when the blanks have none to look for.
    public func usesConcept(_ answer: String, blanks indices: [Int]) -> Bool? {
        let names = keyNames(blanks: indices)
        guard !names.isEmpty else { return nil }
        let code = PracticeSpec.withoutComments(answer, language: language)
        return names.contains { name in
            code.range(of: #"(?<![A-Za-z0-9_])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![A-Za-z0-9_])"#, options: .regularExpression) != nil
        }
    }

    static func withoutComments(_ code: String, language: PracticeLanguage) -> String {
        let marker = language == .go ? "//" : "#"
        return code.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.range(of: marker).map { String(line[..<$0.lowerBound]) } ?? String(line)
        }.joined(separator: "\n")
    }
}

/// Whether a selection is worth a Practice button (R1.1): 15+ words that look like programming.
public enum PracticeDetector {
    public static let minimumWords = 15
    static let docHosts = ["docs.python.org", "pandas.pydata.org", "numpy.org", "go.dev", "pkg.go.dev", "gobyexample.com", "stackoverflow.com",
                           "realpython.com", "developer.mozilla.org", "readthedocs.io", "github.com", "learn.microsoft.com", "peps.python.org"]
    static let keywords: Set<String> = ["def", "func", "import", "return", "class", "lambda", "goroutine", "goroutines", "struct", "interface",
                                        "slice", "slices", "dict", "tuple", "iterator", "generator", "decorator", "dataframe", "pointer",
                                        "channel", "channels", "async", "await", "method", "argument", "arguments", "parameter", "variable",
                                        "array", "integer", "boolean", "exception", "compile", "runtime", "API", "function", "functions"]

    public static func looksLikeCode(_ text: String, url: String? = nil) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= minimumWords else { return false }
        if let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }), docHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        var signals = 0
        if text.contains("```") || text.contains("    ") && text.contains("\n") && text.contains("(") { signals += 2 }
        let codeNames = try! NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+\(?|\b[a-z]+_[a-z_]+\b|\b[A-Za-z_][A-Za-z0-9_]*\(\)|:=|==|->|\[\]"#)
        signals += min(3, codeNames.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)))
        let lower = Set(words.map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() })
        signals += min(2, lower.intersection(keywords.map { $0.lowercased() }).count)
        return signals >= 3
    }
}

// MARK: - Reading older files

/// Fields added later are missing from files written before them, so they decode to their defaults.
extension ExerciseKind: CodingKeyRepresentable {}

extension PracticeAttempt {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(startedAt: try c.decode(Date.self, forKey: .startedAt), kind: try c.decode(ExerciseKind.self, forKey: .kind),
                  seeds: try c.decodeIfPresent([Int].self, forKey: .seeds) ?? [])
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        blank = try c.decodeIfPresent(Int.self, forKey: .blank)
        bug = try c.decodeIfPresent(Int.self, forKey: .bug)
        trace = try c.decodeIfPresent(TraceQuestion.self, forKey: .trace)
        choice = try c.decodeIfPresent(Int.self, forKey: .choice)
        explained = try c.decodeIfPresent(Int.self, forKey: .explained) ?? 0
        confidence = try c.decodeIfPresent(Confidence.self, forKey: .confidence)
        runs = try c.decodeIfPresent([Run].self, forKey: .runs) ?? []
        hints = try c.decodeIfPresent(Int.self, forKey: .hints) ?? 0
        peeked = try c.decodeIfPresent(Bool.self, forKey: .peeked) ?? false
        plan = try c.decodeIfPresent(String.self, forKey: .plan)
        teacherQuestions = try c.decodeIfPresent(Int.self, forKey: .teacherQuestions) ?? 0
        shownSolution = try c.decodeIfPresent(Bool.self, forKey: .shownSolution) ?? false
        rewrote = try c.decodeIfPresent(Bool.self, forKey: .rewrote) ?? false
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        elaboration = try c.decodeIfPresent(String.self, forKey: .elaboration)
        elaborationScore = try c.decodeIfPresent(Double.self, forKey: .elaborationScore)
        elaborationSkipped = try c.decodeIfPresent(Bool.self, forKey: .elaborationSkipped) ?? false
        usedConcept = try c.decodeIfPresent(Bool.self, forKey: .usedConcept)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        scheduled = try c.decodeIfPresent(Bool.self, forKey: .scheduled) ?? false
        score = try c.decodeIfPresent(Double.self, forKey: .score)
    }
}

extension PracticeExercise {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(createdAt: try c.decode(Date.self, forKey: .createdAt), passage: try c.decode(String.self, forKey: .passage),
                  sourceTitle: try c.decodeIfPresent(String.self, forKey: .sourceTitle), sourceURL: try c.decodeIfPresent(String.self, forKey: .sourceURL))
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        state = try c.decode(State.self, forKey: .state)
        spec = try c.decodeIfPresent(PracticeSpec.self, forKey: .spec)
        goodBlanks = try c.decodeIfPresent([Int].self, forKey: .goodBlanks) ?? []
        goodBugs = try c.decodeIfPresent([Int].self, forKey: .goodBugs) ?? []
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 0
        streak = try c.decodeIfPresent(Int.self, forKey: .streak) ?? 0
        lastSuccess = try c.decodeIfPresent(Date.self, forKey: .lastSuccess)
        activities = try c.decodeIfPresent([ExerciseKind: ReviewSchedule].self, forKey: .activities) ?? [:]
        variantOf = try c.decodeIfPresent(UUID.self, forKey: .variantOf)
        harderRequested = try c.decodeIfPresent(Bool.self, forKey: .harderRequested) ?? false
        firstMet = try c.decodeIfPresent(Date.self, forKey: .firstMet)
        schedule = try c.decodeIfPresent(ReviewSchedule.self, forKey: .schedule)
        attempts = try c.decodeIfPresent([PracticeAttempt].self, forKey: .attempts) ?? []
        reported = try c.decodeIfPresent(Bool.self, forKey: .reported) ?? false
    }
}
