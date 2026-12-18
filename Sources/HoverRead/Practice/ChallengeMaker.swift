import Foundation
import HoverReadCore

/// Makes a checked exercise from a passage: the model writes it, HoverRead runs it, and the model gets one chance to repair it.
enum ChallengeMaker {
    static let defaultModel = "gemini-3.8-flash"

    struct Round: Codable {
        var problems: [String]
        var modelSeconds: Double
        var checkSeconds: Double
        var inputTokens: Int
        var outputTokens: Int
    }

    enum Outcome {
        case exercise(PracticeSpec, SpecCheck)
        case notCodeable(String)
        /// Nothing reliable after the repair.
        case dropped(PracticeSpec?, [String])
    }

    /// Sends a request body and gives back the response.
    typealias Send = @Sendable (Data) async throws -> Data

    static func make(passage: String, title: String?, defaultLanguage: PracticeLanguage, model: String = defaultModel, send: Send? = nil) async throws -> (outcome: Outcome, rounds: [Round]) {
        var rounds: [Round] = []
        var body = PracticeWriter.request(passage: passage, title: title, defaultLanguage: defaultLanguage)
        var last: (spec: PracticeSpec?, problems: [String]) = (nil, [])
        for _ in 0..<2 {
            let start = Date()
            let response = if let send { try await send(body) } else { try await GeminiClient.generate(body, model: model, timeout: 300) }
            let tokens = PracticeWriter.tokens(response)
            var round = Round(problems: [], modelSeconds: Date().timeIntervalSince(start), checkSeconds: 0, inputTokens: tokens.input, outputTokens: tokens.output)
            guard let (answer, json) = PracticeWriter.parse(response) else {
                round.problems = ["The answer wasn't complete, valid JSON in the requested shape."]
                rounds.append(round)
                last = (nil, round.problems)
                continue
            }
            switch answer {
            case .notCodeable(let why):
                rounds.append(round)
                return (.notCodeable(why), rounds)
            case .spec(let spec):
                let runner: PracticeRunner = spec.language == .go ? GoRunner() : PythonRunner()
                let check = try await offMain { try SpecVerifier.check(spec, with: runner) }
                round.problems = check.problems
                round.checkSeconds = check.seconds
                rounds.append(round)
                if check.ok { return (.exercise(spec, check), rounds) }
                last = (spec, check.problems)
                body = PracticeWriter.repairRequest(passage: passage, title: title, defaultLanguage: defaultLanguage, previous: json, problems: check.problems)
            }
        }
        return (.dropped(last.spec, last.problems), rounds)
    }

    /// Running programs blocks, so it stays off Swift's shared threads.
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result(catching: work)) } }
    }
}

/// The developer commands behind `--practice` and `--practice-set`.
enum PracticeTool {
    struct Passage: Codable {
        var id: String
        /// "python", "go" or "none" (nothing to program).
        var expect: String
        var title: String
        var source: String
        var text: String
    }

    struct Record: Codable {
        var id: String
        var expect: String
        var got: String
        var rounds: [ChallengeMaker.Round] = []
        var check: SpecCheck?
        var spec: PracticeSpec?
        var note: String?
        var seconds = 0.0
    }

    static func run(_ args: [String]) -> Never {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
        let model = value("--model") ?? ChallengeMaker.defaultModel
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            if let file = value("--practice-set") {
                let out = URL(fileURLWithPath: args[args.firstIndex(of: "--practice-set")! + 2])
                await set(file, to: out, model: model, only: value("--only")?.split(separator: ",").map(String.init),
                          perMinute: value("--per-minute").flatMap(Double.init) ?? 4)
            } else if let file = value("--practice") {
                let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
                let r = await one(Passage(id: file, expect: args.contains("go") ? "go" : "python", title: "", source: "", text: text), model: model)
                show(r)
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }

    /// Keeps a set under the requests per minute of a free key, and waits when the model is busy.
    actor Pace {
        let model: String
        let gap: TimeInterval
        private var next = Date()

        init(model: String, perMinute: Double) {
            self.model = model
            gap = 60 / perMinute
        }

        private func turn() -> TimeInterval {
            let at = max(next, Date())
            next = at.addingTimeInterval(gap)
            return at.timeIntervalSinceNow
        }

        nonisolated func send(_ body: Data) async throws -> Data {
            for attempt in 0... {
                try await Task.sleep(for: .seconds(max(0, await turn())))
                do { return try await GeminiClient.generate(body, model: model, timeout: 300) } catch GeminiError.http(let code, let message)
                    where (code == 429 || code == 503) && attempt < 2 && !message.lowercased().contains("per day") {
                    // Few and far apart: refused requests seem to count towards a free key's 20 a day.
                    try await Task.sleep(for: .seconds(code == 503 ? 120 : 30))
                }
            }
            throw GeminiError.unreadable
        }
    }

    static func one(_ p: Passage, model: String, send: ChallengeMaker.Send? = nil) async -> Record {
        let start = Date()
        var r = Record(id: p.id, expect: p.expect, got: "error")
        do {
            let language = PracticeLanguage(rawValue: p.expect) ?? .python
            let (outcome, rounds) = try await ChallengeMaker.make(passage: p.text, title: p.title.isEmpty ? nil : p.title, defaultLanguage: language, model: model, send: send)
            r.rounds = rounds
            switch outcome {
            case .exercise(let spec, let check): r.got = spec.language.rawValue; r.spec = spec; r.check = check
            case .notCodeable(let why): r.got = "none"; r.note = why
            case .dropped(let spec, let problems): r.got = "dropped"; r.spec = spec; r.note = problems.joined(separator: "\n")
            }
        } catch { r.note = error.localizedDescription }
        r.seconds = Date().timeIntervalSince(start)
        return r
    }

    static func set(_ file: String, to out: URL, model: String, only: [String]?, perMinute: Double) async {
        guard let data = FileManager.default.contents(atPath: file), var passages = try? JSONDecoder().decode([Passage].self, from: data) else { return print("FAIL: can't read \(file)") }
        if let only { passages = passages.filter { only.contains($0.id) } }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // Run again to fill in what failed on the way to the model.
        passages = passages.filter { p in
            guard let d = FileManager.default.contents(atPath: out.appendingPathComponent(p.id + ".json").path) else { return true }
            return (try? JSONDecoder().decode(Record.self, from: d))?.got ?? "error" == "error"
        }
        let pace = Pace(model: model, perMinute: perMinute)
        let send: ChallengeMaker.Send = { try await pace.send($0) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Four at a time: enough to be quick, few enough for the run times to stay honest.
        await withTaskGroup(of: Record.self) { group in
            var waiting = passages[...]
            for _ in 0..<4 { if let p = waiting.popFirst() { group.addTask { await one(p, model: model, send: send) } } }
            for await r in group {
                if let p = waiting.popFirst() { group.addTask { await one(p, model: model, send: send) } }
                try? encoder.encode(r).write(to: out.appendingPathComponent(r.id + ".json"))
                let first = r.rounds.first?.problems.first.map { "  first try: " + $0.prefix(150).replacingOccurrences(of: "\n", with: " ") } ?? ""
                print("\(r.id): \(r.got) (wanted \(r.expect)), \(r.rounds.count) tries, \(Int(r.seconds)) s, bugs \(r.check?.goodBugs.count ?? 0)/\(r.spec?.bugs.count ?? 0)\(first)\(r.got == "error" || r.got == "none" ? "  " + (r.note ?? "") : "")")
                fflush(stdout)
            }
        }
    }

    private static func show(_ r: Record) {
        guard let s = r.spec else { return print("\(r.got): \(r.note ?? "")") }
        print("\(s.concept) (\(s.language.name), difficulty \(s.difficulty)): \(r.got == "dropped" ? "DROPPED\n" + (r.note ?? "") : "checked") in \(Int(r.seconds)) s, \(r.rounds.count) tries")
        print("\n\(s.title)\n\(s.task)\n\n\(s.setup)\n\(s.starter)\n")
        for t in s.tests { print("\(t.hidden ? "hidden " : "")\(t.name): \(t.call) → \(t.expected)") }
        print("\nReference:\n\(s.reference)\n\nHints: \(s.hints)\nWhy: \(s.elaboration.question)")
        for i in r.check?.goodBugs ?? [] { print("Bug: \(s.bugs[i].mistake)") }
    }
}
