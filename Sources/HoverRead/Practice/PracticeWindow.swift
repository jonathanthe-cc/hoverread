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
    var windowState: PracticeWindowState? { state }
    var windowNumber: Int? { window?.windowNumber }

    func windowWillClose(_ notification: Notification) {
        state.leave()
    }
}

/// Which exercise is open, and the session it belongs to, if any.
@MainActor
final class PracticeWindowState: ObservableObject {
    let center: PracticeCenter
    @Published var session: PracticeSession?
    /// The session's plan (R4.6). Empty when one exercise was opened on its own.
    @Published var plan: [SessionPlan.Item] = []
    @Published var index = 0
    /// What the session's start said about its length (L3.3).
    @Published var planNote: String?
    /// The session is over: the reflection is showing (L6.1).
    @Published var reflecting = false
    /// Attempts finished in this session, for the reflection's facts.
    private(set) var finished: [PracticeAttempt] = []

    init(center: PracticeCenter) { self.center = center }

    var inSession: Bool { !plan.isEmpty }

    func open(_ id: UUID, kind: ExerciseKind? = nil) {
        guard let ex = center.exercise(id), ex.isReady else { return }
        if session?.exerciseID == id, plan.isEmpty { return }
        leave()
        session = PracticeSession(center: center, exercise: ex, kind: kind)
    }

    func startSession(minutes: Int, focus: String?) {
        leave()
        let p = center.plan(minutes: minutes, focus: focus)
        planNote = p.note
        guard !p.items.isEmpty else { return }
        plan = p.items
        index = 0
        finished = []
        reflecting = false
        session = center.exercise(plan[0].exercise).map { PracticeSession(center: center, exercise: $0, kind: plan[0].kind) }
    }

    /// The next item of the session, or the reflection after the last one.
    func next() {
        collect()
        guard inSession else { session = nil; return }
        index += 1
        while index < plan.count {
            if let ex = center.exercise(plan[index].exercise), ex.isReady {
                session = PracticeSession(center: center, exercise: ex, kind: plan[index].kind)
                return
            }
            index += 1
        }
        endSession()
    }

    /// Leaving early keeps what was finished (R4.6).
    func endSession() {
        collect()
        session = nil
        reflecting = true
    }

    func closeReflection() {
        reflecting = false
        plan = []
        finished = []
        planNote = nil
    }

    /// The reflection's facts: what you solved, where you needed help, where you were sure but wrong.
    var facts: (solved: Int, attempted: Int, helped: Int, sureButWrong: Int) {
        (finished.filter(\.solved).count, finished.count, finished.filter { $0.helpUsed > 0 || $0.shownSolution }.count,
         finished.filter(\.sureButWrong).count)
    }
    var finishedTitles: [(title: String, attempt: PracticeAttempt)] {
        finished.compactMap { a in
            center.exercises.first { $0.attempts.contains { $0.id == a.id } }?.spec.map { ($0.title, a) }
        }
    }

    private func collect() {
        guard let s = session else { return }
        if let a = s.leave(), !finished.contains(where: { $0.id == a.id }) { finished.append(a) }
    }

    /// Back to the list: an attempt with a run in it counts, even unfinished. In a session, this ends it.
    func leave() {
        if inSession && !reflecting { endSession(); return }
        _ = session?.leave()
        session = nil
    }
}

/// One attempt at one exercise, following the loop in the PRD (§3.1).
@MainActor
final class PracticeSession: ObservableObject {
    enum Phase: Equatable {
        case working, confidence, running, elaborate, compare
        /// Tracing: the question is being worked out by running the reference and its bugs.
        case preparing
        /// Tracing: pick what the call returns.
        case tracing
        /// The why-question from memory, without code (L1.3).
        case recall
    }

    let center: PracticeCenter
    let exerciseID: UUID
    let spec: PracticeSpec
    let passage: String
    let sourceTitle: String?
    let sourceURL: String?
    let goodBlanks: [Int]
    let goodBugs: [Int]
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
    /// "Explain my mistake": the nudge, and whether it's being written.
    @Published var nudge: String?
    @Published var nudging = false
    private(set) var code = ""
    /// The attempt as it was stored, once finished.
    private(set) var recorded: PracticeAttempt?
    private var finished = false
    /// The solution was shown and hidden again; the editor was reset once.
    private var rewriting = false

    init(center: PracticeCenter, exercise ex: PracticeExercise, kind: ExerciseKind? = nil) {
        self.center = center
        exerciseID = ex.id
        spec = ex.spec!
        passage = ex.passage
        sourceTitle = ex.sourceTitle
        sourceURL = ex.sourceURL
        goodBlanks = ex.goodBlanks
        goodBugs = ex.goodBugs
        isFirstMeeting = ex.isNew
        // A first meeting is always from scratch (L5.1).
        attempt = ex.newAttempt(at: Date(), kind: ex.isNew ? .scratch : kind)
        missing = center.runner(for: spec.language).missing
        code = ex.startingCode(for: attempt)
        editor.onChange = { [weak self] text in self?.code = text }
        editor.onRun = { [weak self] in self?.requestRun() }
        editor.setText(code, language: spec.language)
        switch attempt.kind {
        case .explain: phase = .recall
        case .tracing:
            phase = .preparing
            Task { await prepareTrace(ex) }
        default: break
        }
    }

    /// Works out a tracing question; without one (too few distinct wrong answers), it becomes debugging or writing.
    private func prepareTrace(_ ex: PracticeExercise) async {
        if missing == nil, let q = await center.traceQuestion(ex, seed: ex.attempts.count + 1) {
            attempt.trace = q
            phase = .tracing
            return
        }
        attempt.kind = goodBugs.isEmpty ? .scratch : .debugging
        if attempt.kind == .debugging { attempt.bug = goodBugs[ex.attempts.count % goodBugs.count] }
        code = ex.startingCode(for: attempt)
        editor.setText(code, language: spec.language)
        phase = .working
    }

    // MARK: Tracing and recall

    func choose(_ i: Int) {
        guard phase == .tracing, attempt.confidence != nil, attempt.choice == nil else { return }
        attempt.choice = i
        finish()
    }

    func setConfidence(_ c: Confidence) {
        guard attempt.confidence == nil else { return }
        attempt.confidence = c
    }

    /// The why-question without code: graded like the one after passing.
    func checkRecall() {
        let text = elaboration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .recall, attempt.confidence != nil, !text.isEmpty, !grading else { return }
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

    // MARK: Explain my mistake

    var canExplainMistake: Bool { phase == .working && result.map { !$0.passed } == true && nudge == nil && !nudging }

    func explainMistake() {
        guard canExplainMistake, let r = result else { return }
        nudging = true
        attempt.explained += 1
        let answer = code
        Task {
            nudge = await center.explainMistake(spec, code: answer, result: r)
            nudging = false
        }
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
        nudge = nil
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
            // The why-question is asked after writing code, not after fixing or filling in (it comes back on its own).
            if attempt.kind != .scratch && !attempt.shownSolution { finish(); return }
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
        if attempt.kind.runsCode { attempt.code = attempt.code.isEmpty ? code : attempt.code }
        outcome = center.finish(exerciseID, attempt: attempt)
        recorded = attempt
        phase = .compare
    }

    /// Leaving: an attempt with a run, a choice or a shown solution counts; one that was only opened doesn't.
    /// Returns the attempt as recorded, if any.
    @discardableResult
    func leave() -> PracticeAttempt? {
        if finished { return recorded }
        guard !attempt.runs.isEmpty || attempt.shownSolution else { return nil }
        finished = true
        attempt.code = code
        _ = center.finish(exerciseID, attempt: attempt)
        recorded = attempt
        return attempt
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
                ExerciseView(session: session, center: center, state: state, onBack: { state.leave() }, onDone: { state.next() })
            } else if state.reflecting {
                ReflectionView(center: center, state: state)
            } else {
                PracticeHome(center: center, state: state, onOpen: { state.open($0) })
            }
        }
        .frame(minWidth: 860, minHeight: 560)
    }
}

private struct PracticeHome: View {
    @ObservedObject var center: PracticeCenter
    @ObservedObject var state: PracticeWindowState
    let onOpen: (UUID) -> Void
    @AppStorage("practiceSessionMinutes") private var minutes = 20
    @State private var focus = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Practice").font(.system(size: 26, weight: .bold, design: .rounded))
                    Spacer()
                    Text("Default language").font(.system(size: 12)).foregroundStyle(.secondary)
                    Picker("Default language", selection: Binding(get: { center.defaultLanguage }, set: { center.defaultLanguage = $0 })) {
                        ForEach(PracticeLanguage.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                    .help("For passages that aren't about one language, like an algorithm")
                }
                SessionStart(center: center, state: state, minutes: $minutes, focus: $focus)
                if center.visible.isEmpty {
                    Text("Select a passage about Python or Go while you read, then press the </> button. HoverRead writes an exercise in the background, checks that it works, and tells you when it's ready.")
                        .foregroundStyle(.secondary).frame(maxWidth: 520, alignment: .leading)
                }
                section("Due now", center.due) { ex in
                    Button(ex.isNew ? "Start" : "Practise") { onOpen(ex.id) }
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
            let kind = ["scratch": "from scratch", "completion": "fill in the blanks", "debugging": "find the bug", "tracing": "what does it return?"][ex.nextKind.rawValue] ?? ""
            if let due = ex.schedule?.due, due > Date() { return "\(language) · \(kind) · due \(PracticeStyle.when(due))" }
            return "\(language) · \(kind)"
        }
    }
}

private struct ExerciseView: View {
    @ObservedObject var session: PracticeSession
    @ObservedObject var center: PracticeCenter
    @ObservedObject var state: PracticeWindowState
    let onBack: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                TaskColumn(session: session).frame(width: 330)
                Divider()
                VStack(spacing: 0) {
                    switch session.phase {
                    case .elaborate: ElaborateView(session: session)
                    case .compare: CompareView(session: session, nextLabel: state.inSession && state.index < state.plan.count - 1 ? "Next" : "Done", onDone: onDone)
                    case .preparing, .tracing: TraceView(session: session)
                    case .recall: RecallView(session: session)
                    default: WorkArea(session: session)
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
            if state.inSession {
                Button(action: onBack) { Label("End session", systemImage: "xmark") }.buttonStyle(.borderless)
                    .help("Finished exercises still count")
                Text("\(state.index + 1) of \(state.plan.count)").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Button(action: onBack) { Label("Exercises", systemImage: "chevron.left") }.buttonStyle(.borderless)
            }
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

    private var kindLine: String? {
        switch session.attempt.kind {
        case .completion: "Fill in the blank (\(PracticeSpec.blankMark)) so the tests pass."
        case .debugging: "This solution has a bug: some tests fail. Find it and fix it."
        case .tracing: "Read the solution and work out what the call returns."
        case .explain: "Answer from memory, without code."
        case .scratch: nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.spec.language.name.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    Text(session.spec.title).font(.system(size: 18, weight: .semibold, design: .rounded))
                    if let line = kindLine {
                        Text(line).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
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
                // Tracing asks for a call's value: the tests' expected values would give it away.
                if session.attempt.kind != .tracing || session.phase == .compare {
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
                }
                if session.attempt.kind.runsCode && session.phase != .elaborate && session.phase != .compare {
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
                    if !r.passed { mistakeHelp }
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

    @ViewBuilder
    private var mistakeHelp: some View {
        if let nudge = session.nudge {
            Label(nudge, systemImage: "lightbulb").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.12)))
        } else if session.nudging {
            HStack { ProgressView().controlSize(.small); Text("Looking at your mistake…").font(.system(size: 12)).foregroundStyle(.secondary) }
        } else if session.canExplainMistake {
            Button("Explain my mistake") { session.explainMistake() }
                .help("A nudge towards the mistake, never the fix. Sends the task, your code and the failing tests to Gemini. Counts as a hint.")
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
    let nextLabel: String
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
                if let (text, right) = traceResult {
                    Label(text, systemImage: right ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(right ? Color.green : Color.red)
                }
                HStack(alignment: .top, spacing: 12) {
                    if session.attempt.kind.runsCode && !session.attempt.code.isEmpty { code("Yours", session.attempt.code) }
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
                    Button(nextLabel) { onDone() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Spacer()
                    Button("Report a bad exercise") { session.report(); onDone() }.buttonStyle(.link)
                }
            }
            .padding(24)
        }
    }

    private var traceResult: (String, Bool)? {
        guard let q = session.attempt.trace, let c = session.attempt.choice else { return nil }
        let right: String = q.options[q.answer]
        if c == q.answer { return ("Right: \(q.call) returns \(right).", true) }
        let picked: String = q.options[c]
        return ("\(q.call) returns \(right), not \(picked).", false)
    }

    private var outcomeText: String {
        let solved = session.attempt.shownSolution ? "Written again from memory; logged as not solved. " : ""
        switch session.outcome {
        case .firstDay(let due): return solved + "Today's try is for learning. It starts counting \(PracticeStyle.when(due)), as a new problem with new data."
        case .tooSoon(let due): return solved + "Too soon to count for much. It's due \(PracticeStyle.when(due))."
        case .scheduled(let due, _):
            if session.attempt.kind == .explain { return "This question comes back \(PracticeStyle.when(due))." }
            return solved + "Comes back \(PracticeStyle.when(due)), with new data."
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

// MARK: - M2 views: session start, tracing, recall, reflection

private struct SessionStart: View {
    @ObservedObject var center: PracticeCenter
    @ObservedObject var state: PracticeWindowState
    @Binding var minutes: Int
    @Binding var focus: String

    private func dueLine(_ due: Int) -> String {
        due == 0 ? "Nothing is due now. Practising early counts for little."
            : "\(due) to practise, questions included. A session mixes them, so you won't be told which tool each one needs."
    }

    var body: some View {
        let due = SessionPlan.dueItems(center.visible, at: Date()).count
        VStack(alignment: .leading, spacing: 12) {
            if let change = center.lastChange {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last time you said you'd change").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("“\(change)”").font(.system(size: 14, weight: .medium)).italic()
                }
            }
            HStack(spacing: 12) {
                Picker("Length", selection: $minutes) {
                    ForEach(SessionPlan.lengths, id: \.self) { Text("\($0) min").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .labelsHidden()
                Picker("Focus", selection: $focus) {
                    Text("Everything due").tag("")
                    ForEach(center.areas, id: \.self) { Text("Mostly \($0)").tag($0) }
                }
                .frame(width: 190)
                .labelsHidden()
                Spacer()
                Button("Start a session") { state.startSession(minutes: minutes, focus: focus.isEmpty ? nil : focus) }
                    .buttonStyle(.borderedProminent)
                    .disabled(due == 0)
            }
            Text(dueLine(due))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if let note = state.planNote { Text(note).font(.system(size: 12)).foregroundStyle(.orange) }
            ForEach(center.calibration, id: \.confidence) { line in
                Text(Calibration.sentence(line)).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.06)))
    }
}

/// "What does this return?": the solution, one call, and options from the reference and its real bugs.
private struct TraceView: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.phase == .preparing {
                    HStack { ProgressView().controlSize(.small); Text("Preparing the question…").foregroundStyle(.secondary) }
                } else if let q = session.attempt.trace {
                    Text(code).font(PracticeStyle.mono).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                    Text("What does this return?").font(.system(size: 15, weight: .semibold))
                    Text(q.call).font(PracticeStyle.mono).textSelection(.enabled)
                    ConfidenceRow(session: session)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
                            Button { session.choose(i) } label: {
                                HStack { Text(Self.letters[i]).bold(); Text(option).font(PracticeStyle.mono); Spacer() }
                                    .padding(10).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
                            .disabled(session.attempt.confidence == nil)
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    static let letters = ["A", "B", "C", "D"]

    private var code: String {
        let setup = session.spec.setup.trimmingCharacters(in: .whitespacesAndNewlines)
        return (setup.isEmpty ? "" : setup + "\n\n") + session.spec.reference
    }
}

/// How sure are you, before answering (L7.1), for kinds without a run. Keys 1–3 until you've chosen.
private struct ConfidenceRow: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        HStack(spacing: 8) {
            if let c = session.attempt.confidence {
                Label("You said \(c.label)", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Text("First, how sure are you?").font(.system(size: 12, weight: .medium))
                ForEach(Confidence.allCases, id: \.self) { c in
                    Button("\(c.rawValue) \(c.label)") { session.setConfidence(c) }
                        .keyboardShortcut(KeyEquivalent(Character("\(c.rawValue)")), modifiers: [])
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

/// The why-question from memory, without code (L1.3).
private struct RecallView: View {
    @ObservedObject var session: PracticeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("From memory").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(session.spec.elaboration.question).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            ConfidenceRow(session: session)
            TextEditor(text: $session.elaboration)
                .font(.system(size: 13)).frame(height: 120).scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .disabled(session.attempt.confidence == nil)
            HStack {
                Button(session.grading ? "Checking…" : "Check") { session.checkRecall() }
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(session.grading || session.attempt.confidence == nil || session.elaboration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Text("Only the question and your answer are sent to Gemini.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(24)
    }
}

/// The end of a session (L6.1): the facts, then three optional questions. Kept on the Mac (L6.3).
private struct ReflectionView: View {
    @ObservedObject var center: PracticeCenter
    @ObservedObject var state: PracticeWindowState
    @State private var well = ""
    @State private var didnt = ""
    @State private var change = ""

    var body: some View {
        let f = state.facts
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Session done").font(.system(size: 24, weight: .bold, design: .rounded))
                HStack(spacing: 28) {
                    stat("\(f.solved) of \(f.attempted)", "solved")
                    stat("\(f.helped)", "needed help")
                    stat("\(f.sureButWrong)", "sure but wrong")
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(state.finishedTitles.enumerated()), id: \.offset) { _, row in
                        line(row.title, row.attempt)
                    }
                }
                field("What went well?", $well)
                field("What didn't?", $didnt)
                field("What will you change next time?", $change)
                HStack {
                    Button("Save") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    Button("Skip") { state.closeReflection() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Text("All optional. Stays on this Mac.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func save() {
        let f = state.facts
        let r = PracticeReflection(date: Date(), source: "practice", wentWell: well, didnt: didnt, change: change,
                                   solved: f.solved, attempted: f.attempted, helped: f.helped, sureButWrong: f.sureButWrong)
        if !r.isEmpty { center.saveReflection(r) }
        state.closeReflection()
    }

    private func line(_ title: String, _ a: PracticeAttempt) -> some View {
        var text = title
        if a.sureButWrong { text += " · sure but wrong" } else if a.helpUsed > 0 { text += " · with help" }
        let symbol = a.solved ? "checkmark.circle.fill" : "xmark.circle"
        let color: Color = a.solved ? .primary : .secondary
        return Label(text, systemImage: symbol).font(.system(size: 12)).foregroundStyle(color)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium))
            TextField("", text: text, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3)
        }
    }
}
