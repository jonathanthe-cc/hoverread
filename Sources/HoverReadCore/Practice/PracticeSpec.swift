import Foundation

/// The languages Practice can run.
public enum PracticeLanguage: String, Codable, Sendable, CaseIterable {
    case python, go
    public var name: String { self == .python ? "Python" : "Go" }
}

/// One coding challenge, as the model writes it. Nothing in it is trusted until it has been run
/// (`SpecVerifier`): the reference must pass the tests, the starter must fail, the bugs must be caught.
public struct PracticeSpec: Codable, Sendable, Equatable {
    public struct Test: Codable, Sendable, Equatable {
        public var name: String
        /// An expression that calls the function.
        public var call: String
        /// An expression for the right value, worked out by hand by the model, not by running the reference.
        public var expected: String
        public var hidden: Bool

        public init(name: String, call: String, expected: String, hidden: Bool) {
            self.name = name
            self.call = call
            self.expected = expected
            self.hidden = hidden
        }
    }

    /// A realistic mistake: `find` is copied from the reference and swapped for `replace`.
    public struct Bug: Codable, Sendable, Equatable {
        public var find: String
        public var replace: String
        public var mistake: String

        public init(find: String, replace: String, mistake: String) {
            self.find = find
            self.replace = replace
            self.mistake = mistake
        }
    }

    public struct Elaboration: Codable, Sendable, Equatable {
        public var question: String
        public var keyPoints: [String]

        public init(question: String, keyPoints: [String]) {
            self.question = question
            self.keyPoints = keyPoints
        }
    }

    public var language: PracticeLanguage
    public var concept: String
    public var aliases: [String]
    public var area: String
    public var definition: String
    public var function: String
    public var title: String
    public var task: String
    /// Types, helpers and sample data the tests and the answer can use.
    public var setup: String
    public var starter: String
    public var reference: String
    public var tests: [Test]
    /// Code for `random_case(rng)` / `randomCase(r)`: arguments for the function, different for every seed.
    public var randomCase: String
    public var hints: [String]
    /// Pieces of the reference that carry the concept, for completion exercises.
    public var blanks: [String]
    public var bugs: [Bug]
    public var explanation: String
    public var elaboration: Elaboration
    public var difficulty: Int

    public init(language: PracticeLanguage, concept: String, aliases: [String], area: String, definition: String, function: String, title: String,
                task: String, setup: String, starter: String, reference: String, tests: [Test], randomCase: String, hints:
                [String], blanks: [String], bugs: [Bug], explanation: String, elaboration: Elaboration, difficulty: Int) {
        self.language = language
        self.concept = concept
        self.aliases = aliases
        self.area = area
        self.definition = definition
        self.function = function
        self.title = title
        self.task = task
        self.setup = setup
        self.starter = starter
        self.reference = reference
        self.tests = tests
        self.randomCase = randomCase
        self.hints = hints
        self.blanks = blanks
        self.bugs = bugs
        self.explanation = explanation
        self.elaboration = elaboration
        self.difficulty = difficulty
    }

    /// The first tests are shown and the rest hidden, whatever the model said: a wrong label isn't worth a repair.
    public static let visibleTests = 3
    mutating func tidy() {
        for i in tests.indices { tests[i].hidden = i >= min(Self.visibleTests, tests.count - 2) }
    }

    public static let blankMark = "____"

    /// The reference with one of `blanks` taken out. Nil if the piece isn't there exactly once.
    public func blanked(_ i: Int) -> String? { Self.replaceOnce(blanks[i], with: Self.blankMark, in: reference) }

    /// The reference with a bug in it. Nil if the place isn't there exactly once, or nothing changes.
    public func withBug(_ i: Int) -> String? {
        bugs[i].find == bugs[i].replace ? nil : Self.replaceOnce(bugs[i].find, with: bugs[i].replace, in: reference)
    }

    static func replaceOnce(_ piece: String, with new: String, in text: String) -> String? {
        let piece = piece.trimmingCharacters(in: .newlines)
        guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let parts = text.components(separatedBy: piece)
        return parts.count == 2 ? parts[0] + new + parts[1] : nil
    }

    // MARK: Checks that need no running

    /// What is wrong with the spec on paper, in words the model can act on. Empty when it's fine.
    public var problems: [String] {
        var out: [String] = []
        if title.isEmpty || task.isEmpty || concept.isEmpty { out.append("title, task and concept must not be empty.") }
        if !(4...12).contains(tests.count) { out.append("There must be 5 to 8 tests, not \(tests.count).") }
        if Set(tests.map(\.name)).count != tests.count { out.append("Test names must be different from each other.") }
        if hints.count != 3 { out.append("There must be exactly 3 hints.") }
        for (what, code) in [("starter", starter), ("reference", reference)] where !code.contains(function) || function.isEmpty {
            out.append("The \(what) must define the function \(function).")
        }
        if !blanks.indices.contains(where: { blanked($0) != nil }) {
            out.append("No entry of blanks appears exactly once in the reference. Copy them character for character.")
        }
        let leaks = self.leaks
        if !leaks.isEmpty {
            out.append("The exercise must not give away which tool it needs, but " + leaks.map { "\($0.place) contains “\($0.word)”" }.joined(separator: "; ")
                + ". Describe only the problem and the result.")
        }
        return out
    }

    public struct Leak: Equatable, Sendable {
        public var place: String
        public var word: String

        public init(place: String, word: String) {
            self.place = place
            self.word = word
        }
    }

    /// What the reference calls or reaches through a dot, in lowercase without dots and underscores:
    /// `sync.WaitGroup` gives "syncwaitgroup" and "waitgroup". Its own variables are left out.
    private var namesUsed: Set<String> {
        var out: Set<String> = []
        for m in reference.matches(of: #/([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)(\s*\()?/#) {
            let parts = m.1.split(separator: ".").map { $0.lowercased().filter { $0 != "_" } }
            if parts.count > 1 {
                out.insert(parts.joined())
                out.formUnion(parts.dropFirst())
            } else if m.2 != nil, m.1 != function { out.insert(parts[0]) }
        }
        return out
    }

    /// Where the concept's name shows before the exercise is solved. (The signature may still hint at it: a
    /// function that returns a map has to say so.)
    public var leaks: [Leak] {
        // "pandas · groupby": the part after the dot is the tool; the library itself may be named.
        let tool = concept.components(separatedBy: " · ").last ?? concept
        // Models also list ordinary words of the problem ("queue", "missing values") as aliases, so those count only
        // when they name something the solution uses: "wait group" for `sync.WaitGroup`.
        let used = namesUsed.union([AnswerCheck.normalize(tool).filter { $0 != " " }])
        var words: [String] = []
        for (i, w) in ([tool] + aliases).enumerated() {
            let n = AnswerCheck.normalize(w)
            if n.count > 2, !words.contains(n), i == 0 || used.contains(n.filter { $0 != " " }) { words.append(n) }
        }
        // Python's imports name the tool. Go's are added by HoverRead, and its signatures may need the word.
        let shown = language == .python ? starter : starter.matches(of: #/\/\/.*/#).map { String($0.output) }.joined(separator: "\n")
        let places = [("the title", title), ("the task", task), ("the function name", function), ("the starter code", shown)]
            + tests.filter { !$0.hidden }.map { ("the test name “\($0.name)”", $0.name) }
        return places.flatMap { place, text -> [Leak] in
            let t = " " + AnswerCheck.normalize(text) + " "
            return words.filter { t.contains(" \($0) ") }.map { Leak(place: place, word: $0) }
        }
    }
}

// MARK: - Asking a model for a spec

public enum PracticeWriter {
    public static let maxPassageCharacters = 12_000

    /// What came back: a challenge, or why the passage can't be one.
    public enum Answer: Sendable {
        case spec(PracticeSpec)
        case notCodeable(String)
    }

    public static func request(passage: String, title: String?, defaultLanguage: PracticeLanguage, knownConcepts: [String] = []) -> Data {
        body(user: prompt(passage, title, defaultLanguage, knownConcepts))
    }

    /// Sends the spec back with what went wrong when it was checked or run.
    public static func repairRequest(passage: String, title: String?, defaultLanguage: PracticeLanguage, knownConcepts: [String] = [],
                                     previous: Data, problems: [String]) -> Data {
        body(user: prompt(passage, title, defaultLanguage, knownConcepts) + """


        You already wrote this exercise:
        \(String(data: previous, encoding: .utf8) ?? "")

        It was checked by running it, and these problems came up:
        \(problems.prefix(12).map { "- " + $0 }.joined(separator: "\n"))

        Find the cause of each problem. When a test and the reference disagree, work the expected value out again by hand and \
        fix whichever is wrong. Return the whole corrected exercise.
        """)
    }

    private static func prompt(_ passage: String, _ title: String?, _ language: PracticeLanguage, _ known: [String]) -> String {
        "Default language: \(language.rawValue)\nConcepts this reader already has: \(known.isEmpty ? "none" : known.joined(separator: "; "))\n"
            + (title.map { "Page: \($0)\n" } ?? "") + "\nPassage:\n\"\"\"\n" + String(passage.prefix(maxPassageCharacters)) + "\n\"\"\""
    }

    static let system = """
    You write one small coding exercise for a developer who just read the passage, so that they have to use what it teaches. \
    The exercise is checked by running it, offline, so every line must really work.

    FIRST decide whether the passage teaches something that can be practised by writing one function. If it can't (history, \
    biology, opinion, configuration, page layout), set "codeable" to false, say why in "reason" in one sentence, and leave everything else empty or zero.

    LANGUAGE. "python" if the passage is about Python or a Python library, "go" if it is about Go. If it is about neither but \
    the idea works in any language (an algorithm, a data structure), use the default language. If it teaches a feature of \
    another language or system, codeable is false. A description of an algorithm or data structure is codeable even when it is prose.

    CONCEPT. The one thing to practise, as "area · tool": "pandas · groupby", "Go · defer", "algorithms · binary search". Reuse a \
    concept the reader already has, spelled the same, if it is the same thing. "aliases" are 1 to 4 other names someone could \
    use for that same tool ("group by", "WaitGroup"). Only names of the tool: never ordinary words that a description of \
    the problem needs ("list", "sum", "order").

    THE PROBLEM. A realistic situation, 2 to 6 sentences, that is naturally solved with the concept. Say exactly what goes in, \
    what comes out, its type, its order, and what happens in edge cases (empty input, ties, missing values). \
    Never name the concept or its aliases in "title", "task", "function", test names or "starter" (its comments and imports included), and don't hint at the method: \
    finding the right tool is part of the exercise. Say what result is wanted, never how to get it. The answer is 3 to 20 lines. Don't copy the passage's own example.

    CODE. One top-level function, named in "function". It takes plain data (numbers, text, lists, maps, small structs) and returns plain data. When the concept needs \
    something else (a channel, a file, a lock, a callback, a decorator), the function creates and uses it inside, and what it returns shows whether it was used correctly. All the code must be complete and deterministic. No files, network, \
    input, other processes, current time, or sleeping longer than 20 ms.
    - "setup": helper types and data that the tests and the answer use, often empty. It must not contain the solution or helpers that give it away.
    - "starter": the function with its signature (typed, with a one-line docstring or comment) and a placeholder body that runs but returns a wrong or empty result.
    - "reference": the same function solved well, using the concept. It defines only this function, with any helper nested inside it (Go may also need types and their methods next to it).
    - "random_case": see below.

    TESTS. 5 to 8. Each has a short "name" describing the case, a "call" (one expression that calls the function with literal \
    arguments) and "expected" (one expression for the right value). Work out every expected value by hand, step by step, from the task's rules; \
    keep the inputs small enough to do that reliably. The first 3 are shown to the reader; \
    the later ones cover edge cases and are hidden. "call" and "expected" are code, so text needs its quotes. The tests must catch every bug you list.

    BLANKS. 1 to 3 pieces of the reference that carry the concept, each part of one line, copied character for character, that appear exactly once in it.

    BUGS. 3 to 5 mistakes a learner really makes with this concept. "find" is copied character for character from the reference \
    (with its exact indentation) and appears exactly once; "replace" is the mistaken code. The result must still run and return a wrong value for at least \
    one test: no syntax errors, no crashes, no unused variables. "mistake" says what is wrong in one sentence.

    HINTS. Exactly 3: which tool fits; how it is called; nearly the line.
    EXPLANATION. 2 to 4 sentences on why the solution works.
    ELABORATION. One question that makes the reader explain why this approach fits or when it wouldn't, with 2 to 4 key_points.
    DIFFICULTY. 1 (easy) to 5.

    PYTHON (3.13; standard library, numpy and pandas 3).
    - The reference has all the imports it needs. The starter imports only what its signature needs (such as "import pandas as pd"), never the tool to be found \
    (no "from collections import deque"). Imports the tests need go in setup.
    - random_case is "def random_case(rng): ..." where rng is a random.Random. It returns a TUPLE of arguments for the function, e.g. "return (rows, 3)" or "return (df,)".
    - Return real values (list, dict, number, DataFrame), not generators or iterators. Results are compared by type and value: a list \
    is not a tuple. Floats are compared with a tolerance. DataFrames and Series are compared by values, index and column labels; index names and dtypes are ignored.
    - To test that an error is raised, use raises(lambda: f(...)), which gives the exception's class name as a string, or None. To look at the \
    exception itself, use caught(lambda: f(...)), which gives the exception object or None: "str(caught(lambda: f(3)).__cause__)".
    - To test a decorator, context manager or generator, let the function take or return plain values around it.

    GO (1.27, standard library only).
    - No package line and no import lines anywhere: standard library imports are added automatically. Use rand only as the r argument described below.
    - What "setup" declares must not be declared again in the starter or the reference. The function itself is not generic over its arguments' types unless \
    generics are the concept; then give random_case concrete types such as "([]int, int)", never "any".
    - random_case is "func randomCase(r *rand.Rand) (…) { … }" and returns exactly the function's arguments, in order and with the same types. The function has no variadic ("...") parameters.
    - A one-line "if", "for" or "func" literal still needs valid Go syntax: prefer several short lines. Only packages of the standard library exist: constraints come from "cmp" or are written out.
    - "call" must be one expression with a single value. If the function returns (T, error), test it through a function literal: \
    "func() string { v, err := f(x); return fmt.Sprint(v, err) }()". Give expected the same type, as a Go literal. Text always has its quotes inside the JSON string: "\\"closed: 3\\"", "[]int{1, 2}", "map[string]int{}", "int64(3)".
    - Nil and empty slices or maps count as equal. Floats are compared with a tolerance.
    - Exercises with goroutines must finish by themselves and give the same result every time.
    """

    private static func body(user: String) -> Data {
        let string: [String: Any] = ["type": "STRING"], strings: [String: Any] = ["type": "ARRAY", "items": ["type": "STRING"]]
        func object(_ p: [String: Any], _ order: [String]) -> [String: Any] { ["type": "OBJECT", "properties": p, "required": order, "propertyOrdering": order] }
        // Ordered so that the model decides what to teach and solves it before it writes tests and bugs.
        let schema = object([
            "codeable": ["type": "BOOLEAN"], "reason": string, "language": ["type": "STRING", "enum": ["python", "go"]],
            "concept": string, "aliases": strings, "area": string, "definition": string, "function": string, "title": string, "task": string,
            "setup": string, "starter": string, "reference": string,
            "tests": ["type": "ARRAY", "items": object(["name": string, "call": string, "expected": string, "hidden": ["type": "BOOLEAN"]],
                                                       ["name", "call", "expected", "hidden"])],
            "random_case": string, "hints": strings, "blanks": strings,
            "bugs": ["type": "ARRAY", "items": object(["find": string, "replace": string, "mistake": string], ["find", "replace", "mistake"])],
            "explanation": string, "elaboration": object(["question": string, "key_points": strings], ["question", "key_points"]),
            "difficulty": ["type": "INTEGER"],
        ], ["codeable", "reason", "language", "concept", "aliases", "area", "definition", "function", "title", "task", "setup", "starter", "reference",
            "tests", "random_case", "hints", "blanks", "bugs", "explanation", "elaboration", "difficulty"])
        return GeminiReview.body(system: system, user: user, schema: schema, temperature: 0.4)
    }

    /// The answer and its JSON (kept to send back if it needs a repair). Nil when it can't be read.
    public static func parse(_ response: Data) -> (answer: Answer, json: Data)? {
        guard let json = GeminiReview.responseJSON(response), let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return nil }
        return parse(json: data).map { ($0, data) }
    }

    public static func parse(json data: Data) -> Answer? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if json["codeable"] as? Bool == false { return .notCodeable(json["reason"] as? String ?? "This passage has nothing to program.") }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard var spec = try? decoder.decode(PracticeSpec.self, from: data) else { return nil }
        spec.tidy()
        return .spec(spec)
    }

    /// Tokens a response used, including thinking: (in, out).
    public static func tokens(_ response: Data) -> (input: Int, output: Int) {
        let u = (try? JSONSerialization.jsonObject(with: response) as? [String: Any])?["usageMetadata"] as? [String: Any]
        let n = { (k: String) in (u?[k] as? NSNumber)?.intValue ?? 0 }
        return (n("promptTokenCount"), n("candidatesTokenCount") + n("thoughtsTokenCount"))
    }
}
