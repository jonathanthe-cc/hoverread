import AppKit
import SwiftUI
import HoverReadCore

@MainActor
final class PracticeWindowController: NSObject, NSWindowDelegate {
    private let center: PracticeCenter
    private let state: PracticeWindowState
    private var window: NSWindow?

    init(center: PracticeCenter) {
        self.center = center
        state = PracticeWindowState(center: center)
    }

    func show(exercise: UUID?) {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Practice"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = CGSize(width: 860, height: 560)
            w.contentView = NSHostingView(rootView: PracticeRoot(center: center, state: state))
            w.center()
            w.setFrameAutosaveName("PracticeWindow")
            w.delegate = self
            window = w
        }
        if let exercise { state.open(exercise) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var session: PracticeSession? { state.session }
    var windowNumber: Int? { window?.windowNumber }

    func windowWillClose(_ notification: Notification) {
        state.leave()
    }
}

/// Which exercise is open, if any.
@MainActor
final class PracticeWindowState: ObservableObject {
    let center: PracticeCenter
    @Published var session: PracticeSession?

    init(center: PracticeCenter) { self.center = center }

    func open(_ id: UUID) {
        guard let ex = center.exercise(id), ex.isReady else { return }
        if session?.exerciseID == id { return }
        leave()
        session = PracticeSession(center: center, exercise: ex)
    }

    /// Back to the list: an attempt with a run in it counts, even unfinished.
    func leave() {
        session?.leave()
        session = nil
    }
}

/// One attempt at one exercise, following the loop in the PRD (§3.1).
@MainActor
final class PracticeSession: ObservableObject {
    enum Phase: Equatable { case working, confidence, running, elaborate, compare }

    let center: PracticeCenter
    let exerciseID: UUID
    let spec: PracticeSpec
    let passage: String
    let sourceTitle: String?
    let sourceURL: String?
    let goodBlanks: [Int]
    let isFirstMeeting: Bool
    let editor = EditorBridge()

    @Published var attempt: PracticeAttempt
    @Published var phase: Phase = .working
    @Published var result: RunResult?
    @Published var runProblem: String?
    @Published var showingSolution = false
    @Published var showingPassage = false
    @Published var showingPlan = false
    @Published var planText = ""
    @Published var teacher: [PracticeTeacher.Turn] = []
    @Published var teacherBusy = false
    @Published var elaboration = ""
    @Published var grading = false
    @Published var grade: GeminiReview.Grade?
    @Published var outcome: PracticeExercise.Outcome?
    @Published var installing = false
    @Published var missing: String?
    private(set) var code = ""
    private var finished = false
    /// The solution was shown and hidden again; the editor was reset once.
    private var rewriting = false

    init(center: PracticeCenter, exercise ex: PracticeExercise) {
        self.center = center
        exerciseID = ex.id
        spec = ex.spec!
        passage = ex.passage
        sourceTitle = ex.sourceTitle
        sourceURL = ex.sourceURL
        goodBlanks = ex.goodBlanks
        isFirstMeeting = ex.isNew
        attempt = ex.newAttempt(at: Date())
        missing = center.runner(for: spec.language).missing
        code = ex.startingCode(for: attempt)
        editor.onChange = { [weak self] text in self?.code = text }
        editor.onRun = { [weak self] in self?.requestRun() }
        editor.setText(code, language: spec.language)
    }

    var solved: Bool { attempt.solved || (attempt.shownSolution && attempt.rewrote) }
    var visibleTests: [PracticeSpec.Test] { spec.tests.filter { !$0.hidden } }
    var hiddenCount: Int { spec.tests.count - visibleTests.count + attempt.seeds.count }
    /// After two failed runs from scratch, the same problem as fill-in-the-blank (L5.3).
    var offerCompletion: Bool { attempt.kind == .scratch && attempt.failedRuns >= 2 && !goodBlanks.isEmpty && !attempt.shownSolution && phase == .working }

    // MARK: Running

    func requestRun() {
        guard phase == .working, missing == nil else { return }
        if attempt.confidence == nil {
            phase = .confidence
            editor.setEditable(false)
            return
        }
        Task { await run() }
    }

    func pick(_ c: Confidence) {
        guard phase == .confidence else { return }
        attempt.confidence = c
        editor.setEditable(true)
        phase = .working
        Task { await run() }
    }

    private func run() async {
        phase = .running
        runProblem = nil
        let answer = code
        switch await center.run(spec, code: answer, seeds: attempt.seeds) {
        case .failure(let error):
            runProblem = error.localizedDescription
            phase = .working
            return
        case .success(let r):
            result = r
            let passed = r.tests.filter(\.passed).count
            attempt.runs.append(.init(at: Date(), passed: passed, total: max(r.planned, r.tests.count), broke: !r.ran))
            attempt.code = answer
            editor.mark(lines: r.buildErrors.filter { $0.part == "answer" }.compactMap(\.line) + r.tests.filter { !$0.passed }.compactMap(\.line))
            phase = .working
            guard r.passed else { return }
            editor.setEditable(false)
            if attempt.kind == .scratch { attempt.usedConcept = spec.usesConcept(answer, blanks: goodBlanks) }
            if attempt.shownSolution {
                attempt.rewrote = true
                finish()
            } else {
                phase = .elaborate
            }
        }
    }

    // MARK: Help

    func showHint() {
        guard phase == .working, attempt.helpUnlocked, attempt.hints < spec.hints.count else { return }
        attempt.hints += 1
    }

    func peek() {
        guard phase == .working, attempt.helpUnlocked else { return }
        attempt.peeked = true
        showingPassage = true
    }

    func savePlan() {
        let line = planText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        attempt.plan = line
        showingPlan = false
    }

    func switchToCompletion() {
        guard offerCompletion, let blank = goodBlanks.first, let text = spec.blanked(blank) else { return }
        attempt.kind = .completion
        attempt.blank = blank
        code = text
        editor.setText(text, language: spec.language)
        editor.mark(lines: [])
        result = nil
    }

    /// The solution is read, then hidden, and you write it again from memory (L5.4).
    func openSolution() {
        guard phase == .working else { return }
        attempt.shownSolution = true
        showingSolution = true
    }

    func writeFromMemory() {
        guard attempt.shownSolution, !rewriting else { return }
        rewriting = true
        showingSolution = false
        code = attempt.kind == .completion ? (attempt.blank.flatMap { spec.blanked($0) } ?? spec.starter) : spec.starter
        editor.setText(code, language: spec.language)
        editor.mark(lines: [])
        result = nil
        editor.focus()
    }

    func ask(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !teacherBusy else { return }
        teacherBusy = true
        attempt.teacherQuestions += 1
        let history = teacher
        teacher.append(.init(question: q, answer: ""))
        Task {
            let answer = await center.askTeacher(spec, history: history, question: q, solved: solved)
            teacher[teacher.count - 1].answer = answer
            teacherBusy = false
        }
    }

    func installPython() {
        installing = true
        Task {
            let problem = await center.installPython()
            installing = false
            missing = problem ?? center.runner(for: spec.language).missing
        }
    }

    // MARK: After passing

    func checkElaboration() {
        let text = elaboration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !grading else { return }
        grading = true
        Task {
            let g = await center.grade(spec, answer: text)
            grade = g
            attempt.elaboration = text
            attempt.elaborationScore = g.score
            grading = false
            finish()
        }
    }

    func skipElaboration() {
        attempt.elaborationSkipped = true
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        attempt.code = attempt.code.isEmpty ? code : attempt.code
        outcome = center.finish(exerciseID, attempt: attempt)
        phase = .compare
    }

    /// Leaving: an attempt with a run or a shown solution counts; one that was only opened doesn't.
    func leave() {
        guard !finished, !attempt.runs.isEmpty || attempt.shownSolution else { return }
        finished = true
        attempt.code = code
        _ = center.finish(exerciseID, attempt: attempt)
    }

    func report() {
        finished = true
        center.report(exerciseID)
    }
}

// MARK: - Views

enum PracticeStyle {
    static let mono = Font.system(size: 12, design: .monospaced)
    static func when(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "today" }
        if cal.isDateInTomorrow(date) { return "tomorrow" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
        let f = DateFormatter()
        f.dateFormat = days < 7 ? "EEEE" : "EEE d MMM"
        return (days < 7 ? "on " : "on ") + f.string(from: date)
    }
}

private struct PracticeRoot: View {
    @ObservedObject var center: PracticeCenter
    @ObservedObject var state: PracticeWindowState

    var body: some View {
        Group {
            if let session = state.session {
                ExerciseView(session: session, center: center, onBack: { state.leave() })
            } else {
                PracticeHome(center: center, onOpen: { state.open($0) })
            }
        }
        .frame(minWidth: 860, minHeight: 560)
    }
}

private struct PracticeHome: View {
    @ObservedObject var center: PracticeCenter
    let onOpen: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Practice").font(.system(size: 26, weight: .bold, design: .rounded))
                    Spacer()
                    Picker("Default language", selection: Binding(get: { center.defaultLanguage }, set: { center.defaultLanguage = $0 })) {
                        ForEach(PracticeLanguage.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                    .help("For passages that aren't about one language, like an algorithm")
                }
                if center.visible.isEmpty {
                    Text("Select a passage about Python or Go while you read, then press the </> button. HoverRead writes an exercise in the background, checks that it works, and tells you when it's ready.")
                        .foregroundStyle(.secondary).frame(maxWidth: 520, alignment: .leading)
                }
                section("Due now", center.due) { ex in
                    Button(ex.isNew ? "Start" : "Practise") { onOpen(ex.id) }.buttonStyle(.borderedProminent)
                }
                section("Being made", center.making) { _ in
                    ProgressView().controlSize(.small)
                }
                section("Couldn't be made", center.failed) { ex in
                    HStack {
                        Button("Try again") { center.retry(ex.id) }
                        Button("Delete", role: .destructive) { center.remove(ex.id) }
                    }
                }
                section("Coming back later", center.later) { ex in
                    Button("Practise anyway") { onOpen(ex.id) }.help("Practising early counts for little")
                }
            }
            .padding(32)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func section<Trailing: View>(_ title: String, _ items: [PracticeExercise], @ViewBuilder trailing: @escaping (PracticeExercise) -> Trailing) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(title) (\(items.count))").font(.headline)
                ForEach(items) { ex in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ex.spec?.title ?? ex.sourceTitle ?? String(ex.passage.prefix(60)) + "…").font(.system(size: 13, weight: .medium))
                            Text(subtitle(ex)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        trailing(ex)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                }
            }
        }
    }

    private func subtitle(_ ex: PracticeExercise) -> String {
        switch ex.state {
        case .making: return "From " + (ex.sourceTitle ?? "a passage") + ". About 2 minutes."
        case .failed(let why): return why
        case .ready:
            let language = ex.spec?.language.name ?? ""
            if ex.isNew { return "\(language) · new" }
            let kind = ex.nextKind == .completion ? "fill in the blanks" : "from scratch"
            if let due = ex.schedule?.due, due > Date() { return "\(language) · \(kind) · due \(PracticeStyle.when(due))" }
            return "\(language) · \(kind)"
        }
    }
}

private struct ExerciseView: View {
    @ObservedObject var session: PracticeSession
    @ObservedObject var center: PracticeCenter
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                TaskColumn(session: session).frame(width: 330)
                Divider()
                VStack(spacing: 0) {
                    if session.phase == .elaborate {
                        ElaborateView(session: session)
                    } else if session.phase == .compare {
                        CompareView(session: session, onDone: onBack)
                    } else {
                        WorkArea(session: session)
                    }
                }
                .frame(maxWidth: .infinity)
                if center.showTeacher {
                    Divider()
                    TeacherColumn(session: session).frame(width: 300)
                }
            }
        }
        .sheet(isPresented: $session.showingPassage) { PassageSheet(session: session) }
        .sheet(isPresented: $session.showingSolution, onDismiss: { session.writeFromMemory() }) { SolutionSheet(session: session) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: onBack) { Label("Exercises", systemImage: "chevron.left") }.buttonStyle(.borderless)
            Spacer()
            Toggle(isOn: Binding(get: { center.showTeacher }, set: { center.showTeacher = $0 })) {
                Label("Teacher", systemImage: "person.crop.circle.badge.questionmark")
            }
            .toggleStyle(.button)
            .help("A teacher that explains ideas in small steps. It never gives the answer or hints.")
        }
        .padding(.leading, 84) // after the window buttons, in the title bar
        .padding(.trailing, 14)
        .frame(height: 38)
    }
}

private struct TaskColumn: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.spec.language.name.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    Text(session.spec.title).font(.system(size: 18, weight: .semibold, design: .rounded))
                    if session.attempt.kind == .completion {
                        Text("Fill in the blank (\(PracticeSpec.blankMark)) so the tests pass.").font(.callout).foregroundStyle(.orange)
                    }
                }
                Text(session.spec.task).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if !session.spec.setup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DisclosureGroup("Given") {
                        Text(session.spec.setup).font(PracticeStyle.mono).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tests you can see").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(session.visibleTests, id: \.name) { t in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.call).font(PracticeStyle.mono).lineLimit(3)
                            Text("→ " + t.expected).font(PracticeStyle.mono).foregroundStyle(.secondary).lineLimit(3)
                        }
                        .textSelection(.enabled)
                    }
                    Text("+ \(session.hiddenCount) hidden, some with new data each time").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if session.phase != .elaborate && session.phase != .compare {
                    Divider()
                    HelpSection(session: session)
                }
            }
            .padding(18)
        }
    }
}

private struct HelpSection: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Help").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            if !session.attempt.helpUnlocked {
                Text("Hints open after your first run. Trying first, even wrongly, makes the answer stick.").font(.system(size: 12)).foregroundStyle(.secondary)
                if session.showingPlan {
                    TextField("What would you try? (\"I have no idea\" is fine)", text: $session.planText, axis: .vertical)
                        .textFieldStyle(.roundedBorder).onSubmit { session.savePlan() }
                    Button("Unlock help") { session.savePlan() }.disabled(session.planText.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button("I have no idea…") { session.showingPlan = true }.buttonStyle(.link)
                }
            } else {
                ForEach(0..<session.attempt.hints, id: \.self) { i in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        Text(session.spec.hints[i]).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if session.attempt.hints < session.spec.hints.count {
                    Button(["Hint 1: the approach", "Hint 2: how to call it", "Hint 3: nearly the line"][min(2, session.attempt.hints)]) { session.showHint() }
                }
                Button("Peek at the passage") { session.peek() }
                Button("Show solution") { session.openSolution() }.disabled(session.phase != .working || session.attempt.shownSolution)
                Text("Each hint or peek lowers this try's score a little. Failing costs nothing\(session.isFirstMeeting ? " on a first meeting" : "").")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct WorkArea: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        VStack(spacing: 0) {
            if let missing = session.missing { MissingRunner(session: session, message: missing) }
            CodeEditor(bridge: session.editor)
                .frame(minHeight: 220)
                .overlay { if session.phase == .confidence { ConfidencePrompt(session: session) } }
            Divider()
            HStack(spacing: 10) {
                Button {
                    session.requestRun()
                } label: {
                    Label(session.phase == .running ? "Running…" : "Run", systemImage: "play.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(session.phase != .working || session.missing != nil)
                Text("⌘↩").font(.system(size: 11)).foregroundStyle(.secondary)
                if session.phase == .running { ProgressView().controlSize(.small) }
                Spacer()
                if session.offerCompletion {
                    Button("Try it as fill-in-the-blank") { session.switchToCompletion() }
                        .help("The same problem with most of the solution written and the key line left blank")
                }
            }
            .padding(10)
            ResultsView(session: session)
        }
    }
}

private struct MissingRunner: View {
    @ObservedObject var session: PracticeSession
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(message).font(.system(size: 12))
            Spacer()
            if session.spec.language == .python {
                if session.installing { ProgressView().controlSize(.small); Text("Installing…").font(.system(size: 12)) }
                else { Button("Install Python for Practice (about 200 MB)") { session.installPython() } }
            } else {
                Link("Get Go", destination: URL(string: "https://go.dev/dl/")!)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.08))
    }
}

private struct ConfidencePrompt: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        VStack(spacing: 14) {
            Text("How sure are you?").font(.system(size: 16, weight: .semibold, design: .rounded))
            HStack(spacing: 10) {
                ForEach(Confidence.allCases, id: \.self) { c in
                    Button { session.pick(c) } label: {
                        Text("\(c.rawValue)  \(c.label)").frame(minWidth: 100)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(c.rawValue)")), modifiers: [])
                    .controlSize(.large)
                }
            }
            Text("Press 1, 2 or 3. Your answer is compared with the result, not graded.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial))
        .shadow(color: .black.opacity(0.15), radius: 16, y: 6)
    }
}

private struct ResultsView: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let problem = session.runProblem {
                    Text(problem).foregroundStyle(.red).font(.system(size: 12))
                }
                if let r = session.result {
                    summary(r)
                    ForEach(Array(r.buildErrors.enumerated()), id: \.offset) { _, e in
                        errorRow(e.line.map { "line \($0): " } ?? "", e.message, line: e.part == "answer" ? e.line : nil)
                    }
                    ForEach(Array(r.tests.enumerated()), id: \.offset) { _, t in testRow(t) }
                } else if session.missing == nil {
                    Text("Write your answer from memory, then run it. The passage stays hidden until you've tried.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(height: 210)
    }

    @ViewBuilder
    private func summary(_ r: RunResult) -> some View {
        let total = max(r.planned, r.tests.count)
        let failed = total - r.tests.filter(\.passed).count
        let first = session.attempt.runs.count == 1
        let you = first ? (session.attempt.confidence.map { "You said \($0.label). " } ?? "") : ""
        let text: String = {
            if !r.buildErrors.isEmpty { return you + "It didn't \(session.spec.language == .go ? "compile" : "run")." }
            switch r.stop {
            case .timeout: return you + "Your code took too long. Is there an infinite loop?"
            case .memory: return you + "Your code used too much memory (over 512 MB)."
            case .crashed: return you + "Your code crashed before the tests finished."
            case nil: return failed == 0 ? you + "All \(total) tests pass." : you + "\(failed) of \(total) tests failed."
            }
        }()
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(r.passed ? .green : .primary)
        if first && session.attempt.sureButWrong {
            Text("You were sure, so this comes back sooner.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func testRow(_ t: RunResult.TestResult) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: t.passed ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(t.passed ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(.system(size: 12, weight: .medium))
                if !t.passed {
                    if let e = t.error {
                        Button { if let l = t.line { session.editor.goTo(line: l) } } label: {
                            Text((t.line.map { "line \($0): " } ?? "") + e).font(PracticeStyle.mono).foregroundStyle(.red).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                    } else {
                        Text("expected  " + t.expected).font(PracticeStyle.mono).foregroundStyle(.secondary)
                        Text("got       " + t.actual).font(PracticeStyle.mono)
                    }
                }
            }
            .textSelection(.enabled)
        }
    }

    private func errorRow(_ prefix: String, _ message: String, line: Int?) -> some View {
        Button { if let line { session.editor.goTo(line: line) } } label: {
            Text(prefix + message).font(PracticeStyle.mono).foregroundStyle(.red).multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
    }
}

private struct ElaborateView: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("All tests pass\(session.attempt.confidence.map { ". You said \($0.label)." } ?? ".")", systemImage: "checkmark.seal.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.green)
            Text(session.spec.elaboration.question).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $session.elaboration)
                .font(.system(size: 13))
                .frame(height: 110)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            HStack {
                Button(session.grading ? "Checking…" : "Check") { session.checkElaboration() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(session.grading || session.elaboration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Skip") { session.skipElaboration() }.disabled(session.grading)
                Spacer()
                Text("One or two sentences. Only this answer and the question are sent to Gemini.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(24)
    }
}

private struct CompareView: View {
    @ObservedObject var session: PracticeSession
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This was about").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(session.spec.concept).font(.system(size: 18, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    if let url = session.sourceURL.flatMap(URL.init(string:)) {
                        Link((session.sourceTitle ?? "Source") + " ↗", destination: url).font(.system(size: 12))
                    } else if let title = session.sourceTitle {
                        Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Text(session.spec.definition).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if session.attempt.usedConcept == false {
                    Label("Your answer passes without it. Next time, try the reference's way.", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.orange)
                }
                HStack(alignment: .top, spacing: 12) {
                    code("Yours", session.attempt.code)
                    code("Reference", session.spec.reference)
                }
                Text(session.spec.explanation).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let g = session.grade {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your explanation: \(Int((g.score * 100).rounded()))%").font(.system(size: 12, weight: .semibold))
                        Text(g.feedback).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        if !g.missed.isEmpty { Text("Missed: " + g.missed.joined(separator: "; ")).font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                }
                Text(outcomeText).font(.system(size: 13, weight: .medium))
                HStack {
                    Button("Done") { onDone() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Spacer()
                    Button("Report a bad exercise") { session.report(); onDone() }.buttonStyle(.link)
                }
            }
            .padding(24)
        }
    }

    private var outcomeText: String {
        let solved = session.attempt.shownSolution ? "Written again from memory; logged as not solved. " : ""
        switch session.outcome {
        case .firstDay(let due): return solved + "Today's try is for learning. It starts counting \(PracticeStyle.when(due)), as a new problem with new data."
        case .tooSoon(let due): return solved + "Too soon to count for much. It's due \(PracticeStyle.when(due))."
        case .scheduled(let due, _): return solved + "Comes back \(PracticeStyle.when(due)), with new data."
        case nil: return solved
        }
    }

    private func code(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                Text(text).font(PracticeStyle.mono).textSelection(.enabled).padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TeacherColumn: View {
    @ObservedObject var session: PracticeSession
    @State private var question = ""

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Teacher").font(.system(size: 13, weight: .semibold))
                Text("Breaks ideas down into small steps. It won't give the answer or hints; run the tests for that.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if session.teacher.isEmpty {
                            Text("Ask about an idea you're unsure of, like \"what's a closure?\" or \"why do maps need make?\"")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        ForEach(Array(session.teacher.enumerated()), id: \.offset) { i, turn in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(turn.question).font(.system(size: 12, weight: .medium))
                                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                if turn.answer.isEmpty { ProgressView().controlSize(.small) }
                                else { Text(LocalizedStringKey(turn.answer)).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                            }
                            .id(i)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: session.teacher.count) { _, n in withAnimation { proxy.scrollTo(n - 1, anchor: .bottom) } }
            }
            Divider()
            HStack {
                TextField("Ask about an idea…", text: $question).textFieldStyle(.roundedBorder).onSubmit(send)
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain).disabled(session.teacherBusy || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
        }
    }

    private func send() {
        session.ask(question)
        question = ""
    }
}

private struct PassageSheet: View {
    @ObservedObject var session: PracticeSession
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.sourceTitle ?? "The passage").font(.headline)
            ScrollView { Text(session.passage).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            HStack { Spacer(); Button("Back to the exercise") { session.showingPassage = false }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 560, height: 460)
    }
}

private struct SolutionSheet: View {
    @ObservedObject var session: PracticeSession
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The solution").font(.headline)
            Text("Read it, then it's hidden and you write it again from memory. This try is logged as not solved.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView { Text(session.spec.reference).font(PracticeStyle.mono).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            Text(session.spec.explanation).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Hide it and write it from memory") { session.writeFromMemory() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
    }
}
