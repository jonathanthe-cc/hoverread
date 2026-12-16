import AppKit
import Combine
import HoverReadCore

/// Keeps the review lessons: makes them from what you read, writes their cards (on device, or with
/// Gemini if you allow it), schedules them, and reminds you when some are due.
@MainActor
final class ReviewCenter: ObservableObject {
    /// Who writes the cards: Apple's on-device model (private, when Apple Intelligence is on), Gemini
    /// (sends the page to Google), or HoverRead's own sentence picker. `ask` until you choose.
    enum CardWriter: String { case ask, apple, gemini, onDevice }

    enum AddResult {
        case added(Lesson)
        case alreadySaved(Lesson)
        case tooShort
    }

    @Published private(set) var lessons: [Lesson] = []
    /// Lessons whose cards Gemini is writing right now.
    @Published private(set) var writing: Set<UUID> = []
    @Published var notice: String?
    /// Called after lessons change (Obsidian sync listens).
    var onChange: (() -> Void)?
    @Published var cardWriter: CardWriter {
        didSet { defaults.set(cardWriter.rawValue, forKey: "reviewCardWriter") }
    }

    var autoCapture: Bool {
        get { defaults.object(forKey: "reviewAutoCapture") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "reviewAutoCapture") }
    }
    var remindersOn: Bool {
        get { defaults.object(forKey: "reviewReminders") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "reviewReminders") }
    }

    /// Articles shorter than this aren't saved automatically; a passage you add needs `minimumWords`.
    static let autoMinimumWords = 150
    static let minimumWords = 25
    /// Reminders: at most one every few hours, during the day, and only while you're at the Mac.
    static let reminderGap: TimeInterval = 3 * 3600
    static let reminderHours = 9..<21

    private let defaults = UserDefaults.standard
    private let speech: SpeechController
    private let file: URL
    private var reminderTimer: Timer?
    private var listenTimer: Timer?
    private let toast = ReviewToast()
    private let chime = ChimePlayer()
    private lazy var window = ReviewWindowController(center: self)

    /// `storeURL` is for the developer snapshots; the app keeps lessons in Application Support.
    init(speech: SpeechController, storeURL: URL? = nil) {
        self.speech = speech
        cardWriter = CardWriter(rawValue: UserDefaults.standard.string(forKey: "reviewCardWriter") ?? "") ?? .ask
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HoverRead/review", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = storeURL ?? dir.appendingPathComponent("lessons.json")
        load()
        toast.onReview = { [weak self] in self?.openWindow(start: true) }
        toast.onLater = { [weak self] hours in self?.snooze(hours: hours) }
        reminderTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkReminder() }
        }
    }

    var due: [Lesson] {
        let now = Date()
        return lessons.filter { $0.isDue(at: now) }.sorted { $0.schedule.due < $1.schedule.due }
    }

    var nextDue: Date? { lessons.filter { !$0.questions.isEmpty }.map(\.schedule.due).min() }

    // MARK: - Making lessons

    /// Saves what you read as a lesson. Reading the same page (or section) again keeps the one you have.
    @discardableResult
    func add(_ sel: CapturedSelection, automatic: Bool) -> AddResult {
        let words = sel.text.split(whereSeparator: \.isWhitespace).count
        guard words >= (automatic ? Self.autoMinimumWords : Self.minimumWords) else { return .tooShort }
        let title = sel.pageTitle.map(QuestionGenerator.cleanTitle) ?? Self.title(for: sel.text)
        let key = Lesson.key(url: sel.url, section: sel.section, appName: sel.appName, title: title, text: sel.text)
        if let existing = lessons.first(where: { $0.key == key }) {
            // A page that changed before its first review gets fresh cards; otherwise keep its progress.
            guard existing.history.isEmpty, existing.text != sel.text else { return .alreadySaved(existing) }
            update(existing.id) { $0.text = sel.text }
            makeCards(for: existing.id)
            return .alreadySaved(existing)
        }
        // Formulas as Markdown LaTeX, so the lesson (and Gemini's view of it) keeps them readable.
        var lesson = Lesson(key: key, title: title, section: sel.section, url: sel.url, appName: sel.appName,
                            text: String(MathTeX.markdown(sel.text).prefix(60_000)), createdAt: Date())
        if !automatic { lesson.savedByHand = true }
        lessons.insert(lesson, at: 0)
        makeCards(for: lesson.id)
        save()
        return .added(lessons.first { $0.id == lesson.id } ?? lesson)
    }

    /// Saves an article once you've listened to a good part of it (half, or a minute and a half).
    func listening(to sel: CapturedSelection) {
        listenTimer?.invalidate()
        guard autoCapture, sel.label?.hasPrefix("Article") == true || sel.label?.hasPrefix("Section") == true else { return }
        let utterance = speech.utterance
        let started = Date()
        listenTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                guard self.speech.isSpeaking, self.speech.utterance == utterance else { t.invalidate(); return }
                let progress = self.speech.nowPlaying()?.progress ?? 0
                if progress >= 0.5 || Date().timeIntervalSince(started) >= 90 {
                    t.invalidate()
                    self.add(sel, automatic: true)
                }
            }
        }
    }

    /// "Basic concepts of flexbox" from a heading-like first line, else the first words.
    static func title(for text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "#-•* ").union(.whitespaces))
        } ?? ""
        if !firstLine.isEmpty, firstLine.count <= 80, firstLine.split(separator: " ").count <= 10 { return firstLine }
        let words = text.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        return words + "…"
    }

    /// Today's passages from what you read (the Home strip and the menu).
    var highlights: [DailyHighlights.Passage] { DailyHighlights.pick(from: lessons, on: Date()) }

    func remove(_ id: UUID) {
        lessons.removeAll { $0.id == id }
        save()
    }

    func remakeCards(_ id: UUID) { makeCards(for: id) }

    // MARK: - Cards

    /// Cards from HoverRead's own picker straight away (with a summary), then better ones from the
    /// model you chose, if any.
    private func makeCards(for id: UUID) {
        guard let lesson = lessons.first(where: { $0.id == id }) else { return }
        let local = QuestionGenerator.make(title: lesson.title, text: lesson.text, focus: lesson.section)
        let digest = QuestionGenerator.digest(title: lesson.title, text: lesson.text)
        update(id) {
            $0.questions = local
            $0.questionSource = .onDevice
            if $0.summary == nil, !digest.summary.isEmpty { $0.summary = digest.summary }
        }
        writeWithModel(id)
    }

    /// Your choice from the review window or menu. Choosing a model rewrites the cards of lessons not reviewed yet.
    func chooseCardWriter(_ writer: CardWriter) {
        cardWriter = writer
        guard writer == .gemini || writer == .apple else { return }
        for lesson in lessons where lesson.history.isEmpty && lesson.questionSource == .onDevice { writeWithModel(lesson.id) }
    }

    var writerName: String {
        switch cardWriter {
        case .apple: return "Apple Intelligence"
        case .gemini: return "Gemini"
        default: return "this Mac"
        }
    }

    private func writeWithModel(_ id: UUID) {
        let writer = cardWriter
        guard writer == .gemini || writer == .apple,
              let lesson = lessons.first(where: { $0.id == id }), !writing.contains(id) else { return }
        writing.insert(id)
        let (title, text, focus) = (lesson.title, lesson.text, lesson.section)
        Task.detached {
            let result: Result<GeminiReview.Deck?, Error>
            do {
                if writer == .apple {
                    result = .success(try await AppleCardWriter.deck(title: title, text: text, focus: focus))
                } else {
                    let body = GeminiReview.questionsRequest(title: title, text: text, focus: focus)
                    result = .success(GeminiReview.parseDeck(try await GeminiClient.generate(body)))
                }
            } catch { result = .failure(error) }
            await MainActor.run {
                self.writing.remove(id)
                let name = writer == .apple ? "Apple Intelligence" : "Gemini"
                switch result {
                case .success(let deck?):
                    self.update(id) {
                        $0.questions = GeminiReview.verifyQuotes(deck.questions, in: $0.text)
                        $0.questionSource = writer == .apple ? .apple : .gemini
                        if let summary = deck.summary { $0.summary = summary }
                    }
                case .success(nil):
                    self.notice = "\(name)'s cards for “\(title)” didn't come out right, so it keeps the on-device ones."
                case .failure(let error):
                    self.notice = "Using on-device cards (\(name): \(error.localizedDescription))"
                }
            }
        }
    }

    // MARK: - Adding from elsewhere (links, the local API)

    /// Saves an article that wasn't read on screen: a link you pasted, or text sent to the local API.
    @discardableResult
    func addArticle(text: String, title: String?, url: String?, appName: String = "HoverRead") -> AddResult {
        let sel = CapturedSelection(text: text, bounds: nil, appName: appName, bundleID: nil, pid: 0, windowTitle: title,
                                    source: .accessibility, label: "Article", url: url, pageTitle: title)
        return add(sel, automatic: false)
    }

    struct Grade {
        var score: Double
        var feedback: String
        var missed: [String]
        var byGemini: Bool
    }

    /// Checks an own-words answer: with Gemini if you allowed it (only the question, key points and
    /// your answer are sent), else by which key points your words touch.
    func grade(_ q: ReviewQuestion, answer: String) async -> Grade {
        if cardWriter == .gemini {
            let body = GeminiReview.gradeRequest(q, answer: answer)
            if let data = try? await GeminiClient.generate(body), let g = GeminiReview.parseGrade(data) {
                return Grade(score: g.score, feedback: g.feedback, missed: g.missed, byGemini: true)
            }
        } else if cardWriter == .apple, let g = try? await AppleCardWriter.grade(q, answer: answer) {
            return Grade(score: g.score, feedback: g.feedback, missed: g.missed, byGemini: true)
        }
        let local = AnswerCheck.coverage(of: answer, keyPoints: q.keyPoints)
        let feedback = local.score >= 0.8 ? "You touched on every key point."
            : local.score >= 0.4 ? "A good start. Compare with the points you didn't mention."
            : "Have a look at the key points below and the model answer."
        return Grade(score: local.score, feedback: feedback, missed: local.missed, byGemini: false)
    }

    /// Stores a finished review and schedules the next one. Returns when that is.
    @discardableResult
    func record(_ id: UUID, score: Double) -> Date? {
        let now = Date()
        update(id) {
            $0.history.append(ReviewResult(date: now, score: score))
            $0.schedule.record(score: score, at: now)
        }
        return lessons.first { $0.id == id }?.schedule.due
    }

    /// Developer snapshots: puts lessons in as they are.
    func insertForTesting(_ lesson: Lesson) {
        lessons.append(lesson)
    }

    private func update(_ id: UUID, _ change: (inout Lesson) -> Void) {
        guard let i = lessons.firstIndex(where: { $0.id == id }) else { return }
        change(&lessons[i])
        save()
    }

    // MARK: - Window

    func openWindow(start: Bool = false) {
        toast.hide()
        window.show(start: start)
    }

    // MARK: - Reminders

    func checkReminder(force: Bool = false) {
        let now = Date()
        let due = self.due
        guard !due.isEmpty else { return }
        if !force {
            guard remindersOn, !speech.isSpeaking, !window.isVisible,
                  Self.reminderHours.contains(Calendar.current.component(.hour, from: now)),
                  now >= (defaults.object(forKey: "reviewNextReminder") as? Date ?? .distantPast),
                  Self.secondsSinceInput() < 120 // only when you're at the Mac
            else { return }
        }
        defaults.set(now.addingTimeInterval(Self.reminderGap), forKey: "reviewNextReminder")
        toast.show(count: due.count, titles: due.map(\.displayTitle))
        chime.play()
    }

    func snooze(hours: Double) {
        toast.hide()
        defaults.set(Date().addingTimeInterval(hours * 3600), forKey: "reviewNextReminder")
    }

    func playChime() { chime.play() }

    private static func secondsSinceInput() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    // MARK: - Storage (~/Library/Application Support/HoverRead/review/lessons.json)

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lessons = (try? decoder.decode([Lesson].self, from: data)) ?? []
        // Lessons from before summaries existed get one made on this Mac.
        var filled = false
        for i in lessons.indices where lessons[i].summary == nil {
            let s = QuestionGenerator.digest(title: lessons[i].title, text: lessons[i].text).summary
            if !s.isEmpty { lessons[i].summary = s; filled = true }
        }
        if filled { save() }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(lessons) else { return }
        try? data.write(to: file, options: [.atomic])
        onChange?()
    }
}
