import Foundation

/// Checks a spec by running it. Only specs with no `problems` are shown.
public struct SpecCheck: Codable, Sendable {
    /// In words the model can act on.
    public var problems: [String] = []
    /// Bugs that run and make at least one test fail: usable as debugging exercises.
    public var goodBugs: [Int] = []
    /// Bugs that don't fit the reference, don't run, or aren't caught, with why.
    public var droppedBugs: [String] = []
    public var goodBlanks: [Int] = []
    public var seconds = 0.0
    public var ok: Bool { problems.isEmpty }
}

public enum SpecVerifier {
    public static let seeds = [1, 2, 3]

    public static func check(_ spec: PracticeSpec, with runner: PracticeRunner) throws -> SpecCheck {
        let start = Date()
        var out = SpecCheck(problems: spec.problems)
        defer { out.seconds = Date().timeIntervalSince(start) }
        out.goodBlanks = spec.blanks.indices.filter { spec.blanked($0) != nil }

        let reference = try runner.run(spec, answer: spec.reference, seeds: seeds)
        out.problems += describe(reference, what: "the reference solution", tests: spec.tests)
        guard reference.passed else { out.seconds = Date().timeIntervalSince(start); return out }

        let starter = try runner.run(spec, answer: spec.starter, seeds: seeds)
        if !starter.buildErrors.isEmpty { out.problems += describe(starter, what: "the starter code") }
        if starter.passed { out.problems.append("The starter code already passes every test. Its placeholder must give a wrong result.") }

        for i in spec.bugs.indices {
            guard let code = spec.withBug(i) else {
                out.droppedBugs.append("bug \(i + 1) (\(spec.bugs[i].mistake)): its \"find\" text isn't in the reference exactly once")
                continue
            }
            let r = try runner.run(spec, answer: code, seeds: seeds)
            let tests = r.tests.prefix(spec.tests.count)
            if !r.ran {
                out.droppedBugs.append("bug \(i + 1) (\(spec.bugs[i].mistake)): it doesn't run (\(r.buildErrors.first?.message ?? r.stop?.rawValue ?? "?"))")
            } else if tests.contains(where: { !$0.passed && $0.error == nil }) {
                out.goodBugs.append(i)
            } else {
                out.droppedBugs.append("bug \(i + 1) (\(spec.bugs[i].mistake)): " + (tests.allSatisfy(\.passed) ? "no test catches it" : "it crashes instead of returning a wrong value"))
            }
        }
        if out.goodBugs.isEmpty {
            out.problems.append("None of the bugs can be used: " + out.droppedBugs.joined(separator: "; ") + ". Add tests that catch them, or write other bugs.")
        }
        out.seconds = Date().timeIntervalSince(start)
        return out
    }

    /// What went wrong in a run that should have passed.
    static func describe(_ r: RunResult, what: String, tests: [PracticeSpec.Test] = []) -> [String] {
        if !r.buildErrors.isEmpty {
            // The Go program has the tests one after another, from its second line. Name the test and show its code.
            var starts: [Int] = [], next = 2
            for t in tests {
                starts.append(next)
                next += 1 + [t.call, t.expected].reduce(0) { $0 + $1.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 == "\n" }.count }
            }
            var named: Set<Int> = [], out: [String] = []
            for e in r.buildErrors {
                if e.part == "cases", let line = e.line, line < next, let i = starts.lastIndex(where: { $0 <= line }) {
                    guard named.insert(i).inserted else { continue }
                    out.append("Test “\(tests[i].name)” doesn't compile: \(e.message). Its call is ⟦\(tests[i].call)⟧ and its expected is ⟦\(tests[i].expected)⟧; "
                        + "both must be Go expressions with one value of the same type, and text needs quotes.")
                } else {
                    out.append("Running \(what): error in \(place(e.part))\(e.line.map { " line \($0)" } ?? ""): \(e.message)")
                }
            }
            return Array(out.prefix(6))
        }
        var out = r.tests.filter { !$0.passed }.prefix(6).map { t in
            t.error.map { "Running \(what): test “\(t.name)” stopped with \($0)\(t.line.map { " (line \($0))" } ?? "")" }
                ?? "Running \(what): test “\(t.name)” returned \(t.actual), but expected is \(t.expected)"
        }
        switch r.stop {
        case .timeout: out.append("Running \(what): it took too long and was stopped.")
        case .memory: out.append("Running \(what): it used too much memory and was stopped.")
        case .crashed: out.append("Running \(what): the program ended early. \(r.stderr.suffix(600))")
        case nil: break
        }
        return out
    }

    private static func place(_ part: String) -> String {
        switch part {
        case "random": return "random_case"
        case "cases": return "the tests"
        default: return part
        }
    }
}
