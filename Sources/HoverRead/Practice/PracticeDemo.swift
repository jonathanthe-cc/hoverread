import AppKit
import HoverReadCore

/// `HoverRead --practice-demo <record.json> [--auto <folder>]`: opens the Practice window on an exercise from an
/// M0 record (`--practice-set` output). With `--auto`, it walks through a failed run, a hint, the teacher, a
/// passing run and the comparison, and saves a picture of the window after each step.
/// `HoverRead --practice-demo <record.json> <record.json>… --session <folder>`: makes the exercises look practised days
/// ago (the first at level 1, so it traces; the second with its why-question due; the rest new), runs a session through
/// every item, and pictures each step and the reflection.
/// Set HOVERREAD_PRACTICE_DIR to keep the demo's exercises apart from your own.
@MainActor
enum PracticeDemo {
    static var center: PracticeCenter?

    static func start(_ args: [String]) {
        if let j = args.firstIndex(of: "--session"), args.count > j + 1 { return session(args, out: URL(fileURLWithPath: args[j + 1])) }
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

    static func session(_ args: [String], out: URL) {
        let i = args.firstIndex(of: "--practice-demo")!
        let files = args[(i + 1)...].prefix { !$0.hasPrefix("--") }
        let c = PracticeCenter()
        center = c
        var ids: [UUID] = []
        let past = Date().addingTimeInterval(-5 * 86_400)
        for (n, file) in files.enumerated() {
            guard let data = FileManager.default.contents(atPath: file), let r = try? JSONDecoder().decode(PracticeTool.Record.self, from: data), let spec = r.spec
            else { print("FAIL: can't read \(file)"); exit(1) }
            let id = c.insertReady(spec, goodBlanks: r.check?.goodBlanks ?? [], passage: "(passage)", title: r.id)
            c.debugEdit(id) { ex in
                ex.goodBugs = r.check?.goodBugs ?? []
                guard n < 2 else { return }
                var a = ex.newAttempt(at: past, kind: .scratch)
                a.confidence = .fairlySure
                a.runs = [.init(at: past, passed: 9, total: 9, broke: false)]
                a.elaborationScore = 0.7
                ex.finish(a, at: past)
                ex.level = n == 0 ? 1 : 0
                ex.schedule?.due = past.addingTimeInterval(86_400)
                ex.activities[.explain]?.due = n == 1 ? past.addingTimeInterval(86_400) : Date().addingTimeInterval(9 * 86_400)
            }
            ids.append(id)
        }
        c.openWindow()
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task { await walkSession(c, to: out); exit(0) }
    }

    private static func walkSession(_ c: PracticeCenter, to out: URL) async {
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
            for _ in 0..<160 where !ok() { await wait(0.5) }
            if !ok() { print("FAIL: timed out waiting for \(what)") }
        }
        await wait(2)
        shot("0-home")
        guard let state = c.windowState else { return print("FAIL: no window") }
        state.startSession(minutes: 30, focus: nil)
        print("plan: \(state.plan.map { "\($0.kind.rawValue) \($0.concept)" }), note: \(state.planNote ?? "-")")
        var step = 1
        while let s = state.session {
            await wait(1.5)
            await until("the item to be ready") { s.phase != .preparing }
            shot("\(step)a-\(s.attempt.kind.rawValue)")
            switch s.phase {
            case .tracing:
                s.setConfidence(.fairlySure)
                s.choose(s.attempt.trace!.answer)
            case .recall:
                s.setConfidence(.sure)
                s.elaboration = "Because the counter has to be raised before the goroutine starts, otherwise Wait can return early."
                s.checkRecall()
            default:
                s.requestRun()
                await wait(0.4)
                s.pick(.guessing)
                await until("the first run") { s.phase != .running && !s.attempt.runs.isEmpty }
                await wait(0.4)
                if s.result?.passed == false {
                    s.explainMistake()
                    await until("the nudge") { !s.nudging }
                    await wait(0.4)
                    shot("\(step)b-failed-with-nudge")
                    print("nudge: \(s.nudge ?? "")")
                }
                s.editor.setText(s.spec.reference, language: s.spec.language)
                await wait(0.5)
                s.requestRun()
                await until("the passing run") { s.phase != .running && s.attempt.runs.count >= 2 || s.phase == .compare || s.phase == .elaborate }
                if s.phase == .elaborate { s.skipElaboration() }
            }
            await until("the comparison") { s.phase == .compare }
            await wait(0.6)
            shot("\(step)c-compare")
            state.next()
            step += 1
        }
        await wait(0.8)
        shot("9-reflection")
        print("facts: \(state.facts)")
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
