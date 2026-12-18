import AppKit
import Combine
import HoverReadCore

/// Keeps the practice exercises: makes them from passages in the background, runs answers in the
/// sandbox, grades explanations, talks to the teacher and schedules what comes back.
@MainActor
final class PracticeCenter: ObservableObject {
    @Published private(set) var exercises: [PracticeExercise] = []
    /// Session reflections (L6), newest last. Never sent anywhere (L6.3).
    @Published private(set) var reflections: [PracticeReflection] = []
    /// Called after exercises change (the menu's due count).
    var onChange: (() -> Void)?
    /// Called with each saved reflection, which also goes to HoverRead's Notes (L6.3).
    var onReflection: ((PracticeReflection) -> Void)?

    private let defaults = UserDefaults.standard
    private let file: URL
    private let reflectionsFile: URL
    private let toast = PracticeToast()
    private lazy var window = PracticeWindowController(center: self)

    /// For a passage that isn't about one language (an algorithm), the language to practise in (R1.3).
    var defaultLanguage: PracticeLanguage {
        get { PracticeLanguage(rawValue: defaults.string(forKey: "practiceLanguage") ?? "") ?? .python }
        set { defaults.set(newValue.rawValue, forKey: "practiceLanguage"); objectWillChange.send() }
    }
    /// The strong model that writes exercises (R7.1).
    var exerciseModel: String { defaults.string(forKey: "practiceModel") ?? ChallengeMaker.defaultModel }
    /// The teacher beside an exercise: fast and cheap.
    var teacherModel: String { defaults.string(forKey: "practiceTeacherModel") ?? PracticeTeacher.defaultModel }
    var showTeacher: Bool {
        get { defaults.object(forKey: "practiceShowTeacher") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "practiceShowTeacher"); objectWillChange.send() }
    }
    /// The one-time notice of what Practice sends to Google (R7.2).
    var noticeShown: Bool {
        get { defaults.bool(forKey: "practiceNoticeShown") }
        set { defaults.set(newValue, forKey: "practiceNoticeShown") }
    }

    init() {
        file = PracticeFolders.root.appendingPathComponent("exercises.json")
        reflectionsFile = PracticeFolders.root.appendingPathComponent("reflections.json")
        try? FileManager.default.createDirectory(at: PracticeFolders.root, withIntermediateDirectories: true)
        load()
        reflections = Self.read([PracticeReflection].self, from: reflectionsFile) ?? []
        // Exercises that were being made when HoverRead quit won't arrive.
        for i in exercises.indices where exercises[i].state == .making {
            exercises[i].state = .failed("HoverRead was closed while this was being made.")
        }
        toast.onStart = { [weak self] id in self?.openWindow(exercise: id) }
    }

    var visible: [PracticeExercise] { exercises.filter { !$0.reported } }
    var due: [PracticeExercise] {
        let now = Date()
        return visible.filter { $0.isDue(at: now) }.sorted { ($0.schedule?.due ?? $0.createdAt) < ($1.schedule?.due ?? $1.createdAt) }
    }
    /// Everything due, why-questions included: the menu's and the API's count.
    var dueCount: Int { SessionPlan.dueItems(visible, at: Date()).count }
    var making: [PracticeExercise] { visible.filter { $0.state == .making } }
    var failed: [PracticeExercise] { visible.filter { if case .failed = $0.state { return true } else { return false } } }
    var later: [PracticeExercise] {
        let now = Date()
        return visible.filter { $0.isReady && !$0.isDue(at: now) }.sorted { ($0.schedule?.due ?? .distantFuture) < ($1.schedule?.due ?? .distantFuture) }
    }
    func exercise(_ id: UUID) -> PracticeExercise? { exercises.first { $0.id == id } }

    // MARK: - Making exercises

    /// Starts making an exercise from a passage in the background. Returns a short note for the action bar.
    @discardableResult
    func make(text: String, title: String?, url: String?) -> String {
        guard GeminiClient.apiKey() != nil else { return "Practice needs a Gemini key: see Settings" }
        let passage = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let same = visible.first(where: { $0.passage == passage && !isFailed($0) }) {
            return same.state == .making ? "Already making this one" : "Already in Practice"
        }
        var ex = PracticeExercise(createdAt: Date(), passage: passage, sourceTitle: title, sourceURL: url)
        ex.state = .making
        exercises.append(ex)
        save()
        build(ex.id)
        return "Making an exercise: about 2 minutes"
    }

    func retry(_ id: UUID) {
        guard let i = exercises.firstIndex(where: { $0.id == id }) else { return }
        exercises[i].state = .making
        save()
        build(id)
    }

    private func isFailed(_ e: PracticeExercise) -> Bool { if case .failed = e.state { return true } else { return false } }

    private func build(_ id: UUID) {
        guard let ex = exercise(id) else { return }
        let model = exerciseModel
        let language = ex.variantOf.flatMap { exercise($0)?.spec?.language } ?? defaultLanguage
        Task {
            let state: PracticeExercise.State
            var spec: PracticeSpec?
            var blanks: [Int] = []
            var bugs: [Int] = []
            do {
                let (outcome, _) = try await ChallengeMaker.make(passage: ex.passage, title: ex.sourceTitle, defaultLanguage: language, model: model)
                switch outcome {
                case .exercise(let s, let check): state = .ready; spec = s; blanks = check.goodBlanks; bugs = check.goodBugs
                case .notCodeable(let why): state = .failed("There's nothing in this passage to program. " + why)
                case .dropped: state = .failed("Couldn't make a reliable exercise from this; try a longer passage.")
                }
            } catch GeminiError.http(let code, let message) where code == 429 {
                state = .failed(message.lowercased().contains("per day") || message.lowercased().contains("quota")
                                ? "Your Gemini key's daily limit is used up. Try again tomorrow." : "Gemini is busy. Try again in a few minutes.")
            } catch GeminiError.http(503, _) {
                state = .failed("Gemini is busy. Try again in a few minutes.")
            } catch let e as URLError where e.code == .timedOut {
                state = .failed("Gemini took too long to answer. Try again later.")
            } catch {
                state = .failed(error.localizedDescription)
            }
            guard let i = exercises.firstIndex(where: { $0.id == id }) else { return }
            exercises[i].state = state
            exercises[i].spec = spec
            exercises[i].goodBlanks = blanks
            exercises[i].goodBugs = bugs
            save()
            if let spec, ex.variantOf != nil {
                toast.show(id: id, title: "A harder exercise is ready", detail: "\(spec.title) · \(spec.language.name)", canStart: true)
            } else if let spec {
                toast.show(id: id, title: "Exercise ready", detail: "\(spec.title) · \(spec.language.name)", canStart: true)
            } else if case .failed(let why) = state {
                toast.show(id: id, title: "Couldn't make an exercise", detail: why, canStart: false)
            }
        }
    }

    // MARK: - Attempts

    func runner(for language: PracticeLanguage) -> PracticeRunner { language == .go ? GoRunner() : PythonRunner() }

    /// Runs an answer in the sandbox, off the main thread.
    func run(_ spec: PracticeSpec, code: String, seeds: [Int]) async -> Result<RunResult, Error> {
        let runner = runner(for: spec.language)
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: Result { try runner.run(spec, answer: code, seeds: seeds) })
            }
        }
    }

    func installPython() async -> String? {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                do { try PythonRunner().install(); c.resume(returning: nil) } catch { c.resume(returning: error.localizedDescription) }
            }
        }
    }

    /// Stores a finished attempt and moves the schedule.
    func finish(_ id: UUID, attempt: PracticeAttempt) -> PracticeExercise.Outcome? {
        guard let i = exercises.firstIndex(where: { $0.id == id }) else { return nil }
        let outcome = exercises[i].finish(attempt, at: Date())
        let ex = exercises[i]
        save()
        // At the top of the ladder, a harder version is made in the background (R5.4).
        if ex.level == PracticeExercise.maxLevel, !ex.harderRequested, let spec = ex.spec, GeminiClient.apiKey() != nil {
            exercises[i].harderRequested = true
            var variant = PracticeExercise(createdAt: Date(), passage: PracticeWriter.harderPassage(original: ex.passage, solved: spec),
                                           sourceTitle: ex.sourceTitle, sourceURL: ex.sourceURL)
            variant.variantOf = ex.id
            exercises.append(variant)
            save()
            build(variant.id)
        }
        return outcome
    }

    /// Grades the answer to the question after passing (L4.1). Only the question, key points and your answer are sent.
    func grade(_ spec: PracticeSpec, answer: String) async -> GeminiReview.Grade {
        let q = ReviewQuestion(kind: .explain, prompt: spec.elaboration.question, answer: spec.explanation, keyPoints: spec.elaboration.keyPoints)
        if let data = try? await GeminiClient.generate(GeminiReview.gradeRequest(q, answer: answer)), let g = GeminiReview.parseGrade(data) { return g }
        let local = AnswerCheck.coverage(of: answer, keyPoints: q.keyPoints)
        return .init(score: local.score, feedback: "Gemini couldn't grade this just now, so it was matched against the key points.", missed: local.missed)
    }

    /// Asks the teacher. Sent: the exercise's task and concept, and your questions; never your code.
    func askTeacher(_ spec: PracticeSpec, history: [PracticeTeacher.Turn], question: String, solved: Bool) async -> String {
        let body = PracticeTeacher.request(spec: spec, history: history, question: question, solved: solved, model: teacherModel)
        do {
            let data = try await GeminiClient.generate(body, model: teacherModel)
            guard let text = PracticeTeacher.text(from: data) else { return "The teacher's answer couldn't be read. Try asking again." }
            let said = (history.map(\.question) + [question]).joined(separator: " ")
            return PracticeTeacher.guarded(text, spec: spec, solved: solved, learnerSaid: said)
        } catch {
            return "The teacher couldn't answer: \(error.localizedDescription)"
        }
    }

    /// A tracing question: runs the reference and each bug, and keeps the call whose wrong answers are most varied.
    func traceQuestion(_ ex: PracticeExercise, seed: Int) async -> TraceQuestion? {
        guard let spec = ex.spec else { return nil }
        func outputs(_ code: String) async -> [String?] {
            guard case .success(let r) = await run(spec, code: code, seeds: []) else { return [] }
            return spec.tests.map { t in r.tests.first { $0.name == t.name }.flatMap { $0.error == nil ? $0.actual : nil } }
        }
        let right = await outputs(spec.reference)
        var wrong: [[String?]] = []
        for b in ex.goodBugs { if let code = spec.withBug(b) { wrong.append(await outputs(code)) } }
        return TraceQuestion.make(calls: spec.tests.map(\.call), outputs: right, bugOutputs: wrong, seed: UInt64(seed))
    }

    /// "Explain my mistake" (R4.5): a nudge on the fast model. Sent: the task, your code and the failing output.
    func explainMistake(_ spec: PracticeSpec, code: String, result: RunResult) async -> String {
        let body = PracticeMistake.request(spec: spec, code: code, failures: PracticeMistake.failures(result), model: teacherModel)
        do {
            let data = try await GeminiClient.generate(body, model: teacherModel)
            guard let text = PracticeTeacher.text(from: data) else { return "No answer came back. Try again." }
            return PracticeTeacher.guarded(text, spec: spec, solved: true, learnerSaid: "")
        } catch {
            return "Couldn't ask Gemini: \(error.localizedDescription)"
        }
    }

    func saveReflection(_ r: PracticeReflection) {
        reflections.append(r)
        Self.write(reflections, to: reflectionsFile)
        onReflection?(r)
    }

    var lastChange: String? { PracticeReflection.lastChange(reflections) }
    var calibration: [Calibration.Line] { Calibration.lines(exercises.flatMap(\.attempts)) }
    var areas: [String] { Array(Set(visible.compactMap { $0.spec?.area })).sorted() }

    /// A session of about `minutes` from what's due (R4.6, L3).
    func plan(minutes: Int, focus: String?) -> SessionPlan {
        let now = Date()
        let ready = visible.filter(\.isReady)
        return SessionPlan.build(from: SessionPlan.dueItems(ready, at: now), minutes: minutes, focus: focus,
                                 newIDs: Set(ready.filter(\.isNew).map(\.id)))
    }

    /// Hides a bad exercise; its spec stays on disk for prompt tuning (R2.5).
    func report(_ id: UUID) {
        guard let i = exercises.firstIndex(where: { $0.id == id }) else { return }
        exercises[i].reported = true
        save()
    }

    func remove(_ id: UUID) {
        exercises.removeAll { $0.id == id }
        save()
    }

    /// For the developer demo: a checked exercise, ready to open.
    func insertReady(_ spec: PracticeSpec, goodBlanks: [Int], passage: String, title: String?) -> UUID {
        var ex = PracticeExercise(createdAt: Date(), passage: passage, sourceTitle: title)
        ex.state = .ready
        ex.spec = spec
        ex.goodBlanks = goodBlanks
        exercises.append(ex)
        save()
        return ex.id
    }

    var openSession: PracticeSession? { window.session }
    var windowState: PracticeWindowState? { window.windowState }

    /// For the developer demo: change an exercise in place.
    func debugEdit(_ id: UUID, _ change: (inout PracticeExercise) -> Void) {
        guard let i = exercises.firstIndex(where: { $0.id == id }) else { return }
        change(&exercises[i])
        save()
    }
    var windowNumber: Int? { window.windowNumber }

    // MARK: - Window

    func openWindow(exercise: UUID? = nil) {
        window.show(exercise: exercise)
    }

    // MARK: - Storage

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value) { try? data.write(to: url, options: .atomic) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { exercises = try decoder.decode([PracticeExercise].self, from: data) } catch {
            // Keep what couldn't be read rather than writing over it.
            try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("exercises-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(exercises) { try? data.write(to: file, options: .atomic) }
        onChange?()
    }
}
