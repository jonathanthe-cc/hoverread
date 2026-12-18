import AppKit
import HoverReadCore

/// `HoverRead --practice-demo <record.json> [--auto <folder>]`: opens the Practice window on an exercise from an
/// M0 record (`--practice-set` output). With `--auto`, it walks through a failed run, a hint, the teacher, a
/// passing run and the comparison, and saves a picture of the window after each step.
/// Set HOVERREAD_PRACTICE_DIR to keep the demo's exercises apart from your own.
@MainActor
enum PracticeDemo {
    static var center: PracticeCenter?

    static func start(_ args: [String]) {
        guard let i = args.firstIndex(of: "--practice-demo"), args.count > i + 1,
              let data = FileManager.default.contents(atPath: args[i + 1]),
              let record = try? JSONDecoder().decode(PracticeTool.Record.self, from: data), let spec = record.spec
        else { print("FAIL: can't read an exercise from that record"); exit(1) }
        let c = PracticeCenter()
        center = c
        let id = c.insertReady(spec, goodBlanks: record.check?.goodBlanks ?? [], passage: "(The passage for \(record.id).)", title: record.id)
        c.openWindow(exercise: id)
        guard let j = args.firstIndex(of: "--auto"), args.count > j + 1 else { return }
        let out = URL(fileURLWithPath: args[j + 1])
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task { await walk(c, spec: spec, to: out); exit(0) }
    }

    private static func walk(_ c: PracticeCenter, spec: PracticeSpec, to out: URL) async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) {
            guard let n = c.windowNumber else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(n), out.appendingPathComponent(name + ".png").path]
            try? p.run()
            p.waitUntilExit()
            print("saved \(name).png")
        }
        func until(_ what: String, _ ok: () -> Bool) async {
            for _ in 0..<120 where !ok() { await wait(0.5) }
            if !ok() { print("FAIL: timed out waiting for \(what)") }
        }
        await wait(2.5)
        guard let s = c.openSession else { return print("FAIL: no exercise open") }
        shot("1-try")
        s.requestRun()
        await wait(0.6)
        shot("2-confidence")
        s.pick(.sure)
        await until("the first run") { s.phase == .working && s.result != nil }
        await wait(0.4)
        shot("3-failed-run")
        s.showHint()
        c.showTeacher = true
        s.ask("What does it mean for a function to wait for other work to finish?")
        await until("the teacher") { !s.teacherBusy }
        await wait(0.5)
        shot("4-hint-and-teacher")
        print("teacher said: \(s.teacher.last?.answer ?? "")")
        s.editor.setText(spec.reference, language: spec.language)
        await wait(0.5)
        s.requestRun()
        await until("the passing run") { s.phase != .running && s.attempt.runs.count >= 2 }
        await wait(0.4)
        shot("5-explain-why")
        s.skipElaboration()
        await wait(0.6)
        shot("6-compare")
        c.showTeacher = false
        print("runs: \(s.attempt.runs.map { "\($0.passed)/\($0.total)" }), outcome: \(String(describing: s.outcome)), used concept: \(String(describing: s.attempt.usedConcept))")
    }
}
