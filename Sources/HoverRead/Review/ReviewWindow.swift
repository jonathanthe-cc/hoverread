import AppKit
import SwiftUI
import HoverReadCore

// MARK: - Style

enum ReviewStyle {
    static let accentGradient = LinearGradient(colors: [Color(red: 0.42, green: 0.36, blue: 0.95), Color(red: 0.26, green: 0.55, blue: 0.98)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
    static let good = Color(red: 0.20, green: 0.68, blue: 0.45)
    static let soso = Color(red: 0.95, green: 0.62, blue: 0.20)
    static let miss = Color(red: 0.92, green: 0.38, blue: 0.36)

    static func tint(_ kind: QuestionKind) -> Color {
        switch kind {
        case .cloze: return Color(red: 0.40, green: 0.38, blue: 0.95)
        case .choice: return Color(red: 0.10, green: 0.62, blue: 0.66)
        case .explain: return Color(red: 0.93, green: 0.52, blue: 0.22)
        }
    }

    static func label(_ kind: QuestionKind) -> (String, String) {
        switch kind {
        case .cloze: return ("Fill in the blank", "text.cursor")
        case .choice: return ("Multiple choice", "list.bullet.circle")
        case .explain: return ("In your own words", "text.bubble")
        }
    }

    static func color(for score: Double) -> Color { score >= 0.8 ? good : score >= 0.5 ? soso : miss }
}

/// Three fanned cards: HoverRead's review symbol.
struct DeckIcon: View {
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color(red: 0.10, green: 0.62, blue: 0.66).opacity(0.85))
                .frame(width: size * 0.62, height: size * 0.78).rotationEffect(.degrees(-14)).offset(x: -size * 0.12)
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color(red: 0.93, green: 0.52, blue: 0.22).opacity(0.9))
                .frame(width: size * 0.62, height: size * 0.78).rotationEffect(.degrees(12)).offset(x: size * 0.12)
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(ReviewStyle.accentGradient)
                .frame(width: size * 0.62, height: size * 0.78)
                .overlay(Image(systemName: "sparkles").font(.system(size: size * 0.28, weight: .semibold)).foregroundStyle(.white))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
        }
        .frame(width: size, height: size)
    }
}

/// Soft colour behind everything, so the white cards float.
private struct Backdrop: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [Color(red: 0.45, green: 0.40, blue: 0.98).opacity(0.18), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.10, green: 0.70, blue: 0.70).opacity(0.14), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Window

@MainActor
final class ReviewWindowController {
    private let center: ReviewCenter
    private var window: NSWindow?
    private let state: ReviewState

    init(center: ReviewCenter) {
        self.center = center
        state = ReviewState(center: center)
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(start: Bool) {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "HoverRead Review"
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.minSize = CGSize(width: 540, height: 620)
            w.contentView = NSHostingView(rootView: ReviewRoot(center: center, state: state))
            w.center()
            window = w
        }
        if start, !center.due.isEmpty { state.start(center.due) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// What the window shows: the lesson list, or a review session.
@MainActor
final class ReviewState: ObservableObject {
    @Published var session: Session?
    let center: ReviewCenter

    init(center: ReviewCenter) { self.center = center }

    func start(_ lessons: [Lesson]) {
        let ready = lessons.filter { !$0.questions.isEmpty }
        session = ready.isEmpty ? nil : Session(lessons: ready, center: center)
    }
}

/// One sitting: the lessons in the queue, the card you're on, and what you answered.
@MainActor
final class Session: ObservableObject, Identifiable {
    let id = UUID()
    let lessons: [Lesson]
    private let center: ReviewCenter

    @Published var lessonIndex = 0
    @Published var cardIndex = 0
    @Published var flipped = false
    @Published var scores: [Double] = []
    /// Set when the lesson's last card is done: when the next review is.
    @Published var finished: Date?

    init(lessons: [Lesson], center: ReviewCenter) {
        self.lessons = lessons
        self.center = center
    }

    var lesson: Lesson { lessons[lessonIndex] }
    var card: ReviewQuestion { lesson.questions[cardIndex] }
    var lessonScore: Double { scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count) }
    var hasNextLesson: Bool { lessonIndex + 1 < lessons.count }

    func answered(score: Double) {
        scores.append(score)
        withAnimation(.spring(response: 0.6, dampingFraction: 0.82)) { flipped = true }
    }

    /// Fixes the last card's score (the own-words card lets you rate yourself).
    func rescore(_ score: Double) {
        guard !scores.isEmpty else { return }
        scores[scores.count - 1] = score
    }

    func next() {
        if cardIndex + 1 < lesson.questions.count {
            flipped = false
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { cardIndex += 1 }
        } else {
            let due = center.record(lesson.id, score: lessonScore)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { finished = due ?? Date() }
        }
    }

    func nextLesson() {
        guard hasNextLesson else { return }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
            lessonIndex += 1
            cardIndex = 0
            flipped = false
            scores = []
            finished = nil
        }
    }
}

// MARK: - Root

private struct ReviewRoot: View {
    @ObservedObject var center: ReviewCenter
    @ObservedObject var state: ReviewState

    var body: some View {
        ZStack {
            Backdrop()
            if let session = state.session {
                SessionView(session: session, center: center, onExit: { withAnimation(.snappy) { state.session = nil } })
                    .id(session.id)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                HomeView(center: center, onStart: { lessons in withAnimation(.snappy) { state.start(lessons) } })
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(minWidth: 540, minHeight: 620)
    }
}

// MARK: - Home: your lessons

private struct HomeView: View {
    @ObservedObject var center: ReviewCenter
    let onStart: ([Lesson]) -> Void

    var body: some View {
        let due = center.due
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 16) {
                    DeckIcon(size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review").font(.system(size: 30, weight: .bold, design: .rounded))
                        Text(summary(due: due.count)).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 34)

                if center.cardWriter == .ask, !center.lessons.isEmpty { GeminiChoiceCard(center: center) }
                if let notice = center.notice {
                    NoticeCard(text: notice) { center.notice = nil }
                }

                if !due.isEmpty {
                    StartCard(count: due.count, cards: due.reduce(0) { $0 + $1.questions.count }) { onStart(due) }
                } else if !center.lessons.isEmpty {
                    CaughtUpCard(next: center.nextDue)
                }

                let highlights = center.highlights
                if !highlights.isEmpty {
                    HighlightsStrip(passages: highlights, lessons: center.lessons)
                }

                if center.lessons.isEmpty {
                    EmptyCard()
                } else {
                    Text("Lessons").font(.system(size: 15, weight: .semibold, design: .rounded)).padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)], spacing: 14) {
                        ForEach(center.lessons) { lesson in
                            LessonTile(lesson: lesson, writing: center.writing.contains(lesson.id))
                                .onTapGesture { if !lesson.questions.isEmpty { onStart([lesson]) } }
                                .contextMenu {
                                    Button("Review now") { onStart([lesson]) }.disabled(lesson.questions.isEmpty)
                                    if let url = lesson.url.flatMap(URL.init(string:)) {
                                        Button("Open page") { NSWorkspace.shared.open(url) }
                                    }
                                    Button("Make new cards") { center.remakeCards(lesson.id) }
                                    Divider()
                                    Button("Delete lesson", role: .destructive) { withAnimation { center.remove(lesson.id) } }
                                }
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
        }
    }

    private func summary(due: Int) -> String {
        let n = center.lessons.count
        let lessons = n == 1 ? "1 lesson" : "\(n) lessons"
        return due == 0 ? lessons : "\(due) due now · \(lessons)"
    }
}

/// A few passages from what you read, different each day: quick re-reading between reviews.
private struct HighlightsStrip: View {
    let passages: [DailyHighlights.Passage]
    let lessons: [Lesson]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("From your reading today").font(.system(size: 15, weight: .semibold, design: .rounded))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(passages.enumerated()), id: \.offset) { _, p in
                        let lesson = lessons.first { $0.id == p.lessonID }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("“\(p.text)”")
                                .font(.system(size: 13.5, design: .serif)).lineSpacing(3)
                                .lineLimit(6)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            Spacer(minLength: 0)
                            HStack {
                                Text(p.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                if let link = lesson?.link(to: p.text) ?? lesson?.url.flatMap(URL.init(string:)) {
                                    Button { NSWorkspace.shared.open(link) } label: { Image(systemName: "arrow.up.right.square") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Open the page here")
                                }
                            }
                        }
                        .padding(14)
                        .frame(width: 230, height: 150, alignment: .topLeading)
                        .cardBackground(radius: 18)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

private struct StartCard: View {
    let count: Int
    let cards: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(count == 1 ? "1 lesson is ready" : "\(count) lessons are ready")
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                    Text("\(cards) cards · about \(max(1, cards / 2)) min").font(.system(size: 13)).opacity(0.85)
                }
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(.white.opacity(0.22)))
            }
            .foregroundStyle(.white)
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(ReviewStyle.accentGradient))
            .shadow(color: Color(red: 0.35, green: 0.35, blue: 0.95).opacity(hovering ? 0.45 : 0.3), radius: hovering ? 18 : 12, y: 8)
            .scaleEffect(hovering ? 1.01 : 1)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

private struct CaughtUpCard: View {
    let next: Date?
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 28)).foregroundStyle(ReviewStyle.good)
            VStack(alignment: .leading, spacing: 3) {
                Text("All caught up").font(.system(size: 17, weight: .semibold, design: .rounded))
                if let next {
                    Text("Next review \(next.formatted(.relative(presentation: .named))). Tap a lesson to practise early.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(20)
        .cardBackground(radius: 22)
    }
}

private struct EmptyCard: View {
    var body: some View {
        VStack(spacing: 14) {
            DeckIcon(size: 72).opacity(0.9)
            Text("No lessons yet").font(.system(size: 19, weight: .semibold, design: .rounded))
            Text("Listen to an article with HoverRead and it becomes a lesson. Or press the cards button in the bar to save any passage. Its first review comes the next day; after that, the better you remember it, the longer it waits.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(36)
        .cardBackground(radius: 26)
    }
}

private struct GeminiChoiceCard: View {
    @ObservedObject var center: ReviewCenter
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 20, weight: .semibold)).foregroundStyle(ReviewStyle.accentGradient)
                .frame(width: 38, height: 38).background(Circle().fill(Color.accentColor.opacity(0.12)))
            VStack(alignment: .leading, spacing: 8) {
                Text("Sharper questions with an AI?").font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("Cards are picked from the page's own sentences now. Gemini writes the best ones and grades your own-words answers, but the page text is sent to Google. Apple Intelligence stays on this Mac but is slower and sometimes gets an answer wrong.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PillButton(title: "Use Gemini", prominent: true) { center.chooseCardWriter(.gemini) }
                    if AppleCardWriter.isAvailable {
                        PillButton(title: "Apple Intelligence", prominent: false) { center.chooseCardWriter(.apple) }
                    }
                    PillButton(title: "Keep as is", prominent: false) { center.chooseCardWriter(.onDevice) }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .cardBackground(radius: 22)
    }
}

private struct NoticeCard: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

private struct LessonTile: View {
    let lesson: Lesson
    let writing: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DueChip(lesson: lesson)
                Spacer()
                if writing {
                    ProgressView().controlSize(.small).help("Writing better cards")
                } else if lesson.questionSource != .onDevice {
                    Image(systemName: lesson.questionSource == .apple ? "apple.intelligence" : "sparkles")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .help(lesson.questionSource == .apple ? "Cards by Apple Intelligence" : "Cards by Gemini")
                }
            }
            Text(lesson.displayTitle)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
            if let summary = lesson.summary {
                Text(summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                    .help(summary)
            }
            HStack(spacing: 6) {
                Text(lesson.host ?? lesson.appName).lineLimit(1)
                Text("·")
                Text(lesson.questions.isEmpty ? "too short for cards" : "\(lesson.questions.count) cards")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            StepDots(step: lesson.schedule.strength, total: ReviewSchedule.strengthSteps.count)
        }
        .padding(16)
        .cardBackground(radius: 20, lifted: hovering)
        .scaleEffect(hovering ? 1.015 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

private struct DueChip: View {
    let lesson: Lesson
    var body: some View {
        let isDue = lesson.isDue(at: Date())
        Text(isDue ? "Due now" : lesson.history.isEmpty ? "New · \(lesson.schedule.due.formatted(.relative(presentation: .named)))" : lesson.schedule.due.formatted(.relative(presentation: .named)))
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(isDue ? .white : .secondary)
            .background(Capsule().fill(isDue ? AnyShapeStyle(ReviewStyle.accentGradient) : AnyShapeStyle(Color.primary.opacity(0.07))))
    }
}

/// How far a lesson is along its review intervals.
private struct StepDots: View {
    let step: Int
    let total: Int
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { i in
                Capsule().fill(i < step ? AnyShapeStyle(ReviewStyle.accentGradient) : AnyShapeStyle(Color.primary.opacity(0.1)))
                    .frame(height: 4)
            }
        }
        .help(step == 0 ? "Not yet remembered" : "Remembered for about \(Int(ReviewSchedule.strengthSteps[step - 1])) days or more")
    }
}

// MARK: - Session

private struct SessionView: View {
    @ObservedObject var session: Session
    @ObservedObject var center: ReviewCenter
    let onExit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button(action: onExit) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30).background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Back to lessons (Esc)")
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.lesson.displayTitle).font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1)
                    Text(session.lessons.count > 1 ? "Lesson \(session.lessonIndex + 1) of \(session.lessons.count)" : session.lesson.host ?? session.lesson.appName)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)

            ProgressDots(count: session.lesson.questions.count, current: session.finished == nil ? session.cardIndex : session.lesson.questions.count,
                         scores: session.scores)
                .padding(.horizontal, 28)
                .padding(.top, 14)

            Spacer(minLength: 16)
            ZStack {
                if let due = session.finished {
                    SummaryCard(session: session, due: due, onDone: onExit)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    Deck(remaining: session.lesson.questions.count - session.cardIndex - 1) {
                        CardView(session: session, center: center, question: session.card)
                            .id(session.card.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                    removal: .move(edge: .leading).combined(with: .opacity)))
                    }
                }
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 28)
        }
    }
}

/// One segment per card, coloured by how it went.
private struct ProgressDots: View {
    let count: Int
    let current: Int
    let scores: [Double]
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i < scores.count ? AnyShapeStyle(ReviewStyle.color(for: scores[i]))
                          : i == current ? AnyShapeStyle(ReviewStyle.accentGradient) : AnyShapeStyle(Color.primary.opacity(0.1)))
                    .frame(height: 6)
            }
        }
        .animation(.easeOut(duration: 0.25), value: scores)
    }
}

/// The current card with the rest of the deck peeking out behind it.
private struct Deck<Content: View>: View {
    let remaining: Int
    @ViewBuilder let content: Content
    var body: some View {
        content
            .background {
                // Sized to the card in front, peeking out below it.
                ZStack {
                    ForEach((0..<min(remaining, 2)).reversed(), id: \.self) { i in
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
                            .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
                            .scaleEffect(x: 1 - 0.05 * CGFloat(i + 1), y: 1)
                            .offset(y: 12 * CGFloat(i + 1))
                            .opacity(0.9 - 0.25 * Double(i))
                    }
                }
            }
            .padding(.bottom, CGFloat(min(remaining, 2)) * 12)
        .frame(maxWidth: 560)
    }
}

/// A card that turns over to show the answer. Front until it's halfway round, then the back.
private struct Flip<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let front: Front
    let back: Back
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        ZStack {
            if angle < 90 { front } else { back.rotation3DEffect(.degrees(180), axis: (0, 1, 0)) }
        }
        .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.35)
    }
}

private struct CardView: View {
    @ObservedObject var session: Session
    @ObservedObject var center: ReviewCenter
    let question: ReviewQuestion

    @State private var typed = ""
    @State private var chosen: Int?
    @State private var correct = false
    @State private var grade: ReviewCenter.Grade?
    @State private var grading = false
    @State private var rating: Double?
    @FocusState private var focused: Bool

    /// Snapshot states for `--render-review`: what was typed or chosen, and the grade.
    struct Preset {
        var typed = ""
        var chosen: Int?
        var correct = false
        var grade: ReviewCenter.Grade?
    }

    init(session: Session, center: ReviewCenter, question: ReviewQuestion, preset: Preset? = nil) {
        self.session = session
        self.center = center
        self.question = question
        if let preset {
            _typed = State(initialValue: preset.typed)
            _chosen = State(initialValue: preset.chosen)
            _correct = State(initialValue: preset.correct)
            _grade = State(initialValue: preset.grade)
        }
    }

    var body: some View {
        Flip(angle: session.flipped ? 180 : 0, front: front, back: back)
    }

    // MARK: Front

    private var front: some View {
        CardShell(kind: question.kind) {
            switch question.kind {
            case .cloze: clozeFront
            case .choice: choiceFront
            case .explain: explainFront
            }
        }
    }

    private var clozeFront: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(blanked(question.prompt, filler: typed))
                .font(.system(size: 19, weight: .regular, design: .serif))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                TextField("Type the missing word", text: $typed)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, design: .rounded))
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ReviewStyle.tint(.cloze).opacity(focused ? 0.6 : 0.15), lineWidth: 1.5))
                    .focused($focused)
                    .onSubmit(checkCloze)
                PillButton(title: typed.isEmpty ? "Show" : "Check", prominent: !typed.isEmpty, tint: ReviewStyle.tint(.cloze), action: checkCloze)
            }
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var choiceFront: some View {
        let lines = question.prompt.components(separatedBy: "\n")
        return VStack(alignment: .leading, spacing: 18) {
            Text(lines[0]).font(.system(size: lines.count > 1 ? 14 : 19, weight: lines.count > 1 ? .medium : .regular, design: lines.count > 1 ? .rounded : .serif))
                .foregroundStyle(lines.count > 1 ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            if lines.count > 1 {
                Text(blanked(lines.dropFirst().joined(separator: "\n"), filler: chosen.map { question.options[$0] } ?? ""))
                    .font(.system(size: 18, design: .serif)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 9) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                    OptionRow(letter: "ABCDE".map(String.init)[i], text: option, state: optionState(i)) { choose(i) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [])
                }
            }
        }
    }

    private var explainFront: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(question.prompt).font(.system(size: 19, design: .serif)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $typed)
                    .font(.system(size: 14.5))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(10)
                if typed.isEmpty {
                    Text("Explain it as if to a friend. A few sentences is plenty.")
                        .font(.system(size: 14.5)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 170)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ReviewStyle.tint(.explain).opacity(focused ? 0.6 : 0.15), lineWidth: 1.5))
            HStack {
                Text(center.cardWriter == .gemini ? "Gemini reads your answer (not the page)"
                     : center.cardWriter == .apple ? "Apple Intelligence reads your answer, on this Mac"
                     : "Checked on this Mac against the key points")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                if grading {
                    ProgressView().controlSize(.small)
                    Text("Reading your answer…").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    PillButton(title: typed.isEmpty ? "Show answer" : "Check  ⌘↩", prominent: !typed.isEmpty, tint: ReviewStyle.tint(.explain), action: checkExplain)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    // MARK: Back

    private var back: some View {
        CardShell(kind: question.kind) {
            VStack(alignment: .leading, spacing: 18) {
                if question.kind == .explain { explainBack } else { factBack }
                HStack {
                    Spacer()
                    PillButton(title: isLastCard ? "Finish  ↩" : "Next  ↩", prominent: true, action: { session.next() })
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var factBack: some View {
        VStack(alignment: .leading, spacing: 16) {
            ResultBadge(score: correct ? 1 : 0, title: correct ? "Correct" : typedNothing ? "Here's the answer" : "Not quite")
            VStack(alignment: .leading, spacing: 6) {
                Text("ANSWER").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).kerning(0.6)
                Text(question.answer).font(.system(size: 22, weight: .semibold, design: .rounded))
                if !correct, !typedNothing {
                    Text("You said: \(question.kind == .choice ? chosen.map { question.options[$0] } ?? "" : typed)")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            if !question.explanation.isEmpty {
                Text(highlighted(question.explanation, question.answer))
                    .font(.system(size: 14.5, design: .serif)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ReviewStyle.tint(question.kind).opacity(0.08)))
            }
            if let quote = question.quote, let link = session.lesson.link(to: quote) {
                Button { NSWorkspace.shared.open(link) } label: {
                    Label("Open the page at this sentence", systemImage: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(ReviewStyle.tint(question.kind))
                .help(quote)
            }
        }
    }

    private var explainBack: some View {
        let score = rating ?? grade?.score ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            ResultBadge(score: score, title: typedNothing ? "Here's what to remember" : score >= 0.8 ? "Got it" : score >= 0.5 ? "Partly there" : "Worth another look")
            if let feedback = grade?.feedback, !typedNothing {
                Text(feedback).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("KEY POINTS").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).kerning(0.6)
                ForEach(question.keyPoints, id: \.self) { point in
                    let missed = typedNothing || grade?.missed.contains(point) == true
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: missed ? "circle" : "checkmark.circle.fill")
                            .foregroundStyle(missed ? Color.secondary : ReviewStyle.good)
                            .font(.system(size: 12))
                        Text(point).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ReviewStyle.tint(.explain).opacity(0.08)))
            if !typedNothing {
                HStack(spacing: 6) {
                    Text("How did it go?").font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach([(0.0, "Missed"), (0.6, "Partly"), (1.0, "Got it")], id: \.0) { value, label in
                        let selected = abs(score - value) < 0.001 || (rating == nil && bucket(score) == value)
                        Button(label) { rating = value; session.rescore(value) }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .foregroundStyle(selected ? .white : .primary)
                            .background(Capsule().fill(selected ? AnyShapeStyle(ReviewStyle.color(for: value)) : AnyShapeStyle(Color.primary.opacity(0.06))))
                    }
                }
            }
        }
    }

    // MARK: Actions

    private var isLastCard: Bool { session.cardIndex + 1 == session.lesson.questions.count }
    private var typedNothing: Bool {
        switch question.kind {
        case .choice: return chosen == nil
        default: return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func checkCloze() {
        guard !session.flipped else { return }
        correct = AnswerCheck.matches(typed, answer: question.answer, accepted: question.accepted)
        session.answered(score: correct ? 1 : 0)
    }

    private func choose(_ i: Int) {
        guard chosen == nil else { return }
        withAnimation(.easeOut(duration: 0.2)) { chosen = i }
        correct = i == question.answerIndex
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { session.answered(score: correct ? 1 : 0) }
    }

    private func checkExplain() {
        guard !grading, !session.flipped else { return }
        let answer = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { session.answered(score: 0); return }
        grading = true
        Task {
            let g = await center.grade(question, answer: answer)
            grade = g
            grading = false
            session.answered(score: g.score)
        }
    }

    private func optionState(_ i: Int) -> OptionRow.State {
        guard let chosen else { return .idle }
        if i == question.answerIndex { return .right }
        return i == chosen ? .wrong : .dimmed
    }

    private func bucket(_ score: Double) -> Double { score >= 0.8 ? 1 : score >= 0.5 ? 0.6 : 0 }

    /// The sentence with its blank drawn as a soft pill, showing what you've typed so far.
    private func blanked(_ prompt: String, filler: String) -> AttributedString {
        let parts = prompt.components(separatedBy: ReviewQuestion.blank)
        var out = AttributedString(parts[0])
        if parts.count > 1 {
            var pill = AttributedString(filler.isEmpty ? "\u{2007}\u{2007}\u{2007}\u{2007}\u{2007}\u{2007}\u{2007}" : "\u{2007}\(filler)\u{2007}")
            pill.backgroundColor = ReviewStyle.tint(question.kind).opacity(0.16)
            pill.foregroundColor = ReviewStyle.tint(question.kind)
            pill.font = .system(size: 18, weight: .semibold, design: .rounded)
            out += pill
            out += AttributedString(parts.dropFirst().joined(separator: ReviewQuestion.blank))
        }
        return out
    }

    private func highlighted(_ text: String, _ term: String) -> AttributedString {
        var out = AttributedString(text)
        if let r = out.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            out[r].font = .system(size: 14.5, weight: .bold, design: .serif)
            out[r].foregroundColor = ReviewStyle.tint(question.kind)
        }
        return out
    }
}

/// The white, rounded card itself, with its kind shown at the top.
private struct CardShell<Content: View>: View {
    let kind: QuestionKind
    @ViewBuilder let content: Content

    var body: some View {
        let (label, symbol) = ReviewStyle.label(kind)
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(label.uppercased()).kerning(0.6)
            }
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(ReviewStyle.tint(kind))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(ReviewStyle.tint(kind).opacity(0.12)))
            content
        }
        .padding(30)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        .cardBackground(radius: 28, lifted: true)
    }
}

private struct OptionRow: View {
    enum State { case idle, right, wrong, dimmed }
    let letter: String
    let text: String
    let state: State
    let action: () -> Void
    @SwiftUI.State private var hovering = false

    var body: some View {
        Button { if state == .idle { action() } } label: {
            HStack(spacing: 12) {
                Text(letter)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(badge))
                    .foregroundStyle(state == .right || state == .wrong ? .white : .primary)
                Text(text).font(.system(size: 14.5)).multilineTextAlignment(.leading)
                Spacer()
                if state == .right { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(ReviewStyle.good) }
                if state == .wrong { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(ReviewStyle.miss) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(border, lineWidth: 1.5))
            .opacity(state == .dimmed ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = state == .idle && $0 }
    }

    private var badge: Color {
        switch state {
        case .right: return ReviewStyle.good
        case .wrong: return ReviewStyle.miss
        default: return Color.primary.opacity(0.08)
        }
    }
    private var fill: Color {
        switch state {
        case .right: return ReviewStyle.good.opacity(0.12)
        case .wrong: return ReviewStyle.miss.opacity(0.12)
        default: return Color.primary.opacity(hovering ? 0.07 : 0.035)
        }
    }
    private var border: Color {
        switch state {
        case .right: return ReviewStyle.good.opacity(0.6)
        case .wrong: return ReviewStyle.miss.opacity(0.6)
        default: return hovering ? ReviewStyle.tint(.choice).opacity(0.45) : .clear
        }
    }
}

private struct ResultBadge: View {
    let score: Double
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: score >= 0.8 ? "checkmark.circle.fill" : score >= 0.5 ? "circle.lefthalf.filled" : "arrow.uturn.backward.circle.fill")
                .font(.system(size: 26))
                .foregroundStyle(ReviewStyle.color(for: score))
                .symbolEffect(.bounce, value: title)
            Text(title).font(.system(size: 20, weight: .semibold, design: .rounded))
        }
    }
}

private struct SummaryCard: View {
    @ObservedObject var session: Session
    let due: Date
    let onDone: () -> Void
    @State private var shown = 0.0

    var body: some View {
        let score = session.lessonScore
        VStack(spacing: 18) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
                Circle().trim(from: 0, to: shown)
                    .stroke(ReviewStyle.color(for: score), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(Int((score * 100).rounded()))%").font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("\(session.scores.filter { $0 >= 0.8 }.count) of \(session.scores.count) right").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, height: 150)
            .onAppear { withAnimation(.spring(response: 1.0, dampingFraction: 0.9).delay(0.15)) { shown = max(score, 0.02) } }

            Text(score >= 0.8 ? "Nicely remembered" : score >= 0.5 ? "Getting there" : "This one needs another pass")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(score >= 0.5 ? "Next review \(due.formatted(.relative(presentation: .named))), \(due.formatted(date: .abbreviated, time: .omitted))."
                 : "It comes back tomorrow, while it's still fresh.")
                .font(.system(size: 13.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                if session.hasNextLesson {
                    PillButton(title: "Done", prominent: false, action: onDone)
                    PillButton(title: "Next lesson  ↩", prominent: true) { session.nextLesson() }.keyboardShortcut(.defaultAction)
                } else {
                    PillButton(title: "Done  ↩", prominent: true, action: onDone).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 6)
        }
        .padding(36)
        .frame(maxWidth: 560, minHeight: 380)
        .cardBackground(radius: 28, lifted: true)
    }
}

private struct PillButton: View {
    let title: String
    var prominent: Bool
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .padding(.horizontal, 18).padding(.vertical, 9)
                .foregroundStyle(prominent ? .white : .primary)
                .background(Capsule().fill(prominent ? (tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(ReviewStyle.accentGradient))
                                           : AnyShapeStyle(Color.primary.opacity(hovering ? 0.1 : 0.06))))
                .brightness(prominent && hovering ? 0.05 : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private extension View {
    func cardBackground(radius: CGFloat, lifted: Bool = false) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(lifted ? 0.12 : 0.06), radius: lifted ? 22 : 10, y: lifted ? 10 : 4)
        )
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }
}

// MARK: - Developer snapshots (`HoverRead --render-review <dir>`)

/// Renders the review screens to PNGs without showing them, to check the design in light and dark.
@MainActor
enum ReviewSnapshots {
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let speech = SpeechController(voices: VoiceSettings())
        let center = ReviewCenter(speech: speech, storeURL: dir.appendingPathComponent("lessons.json"))
        center.cardWriter = .ask
        let text = (try? String(contentsOf: dir.appendingPathComponent("page.txt"), encoding: .utf8)) ?? "# Sample\n\nNothing here."
        var lesson = Lesson(key: "a", title: "Basic concepts of flexbox", url: "https://developer.mozilla.org/en-US/docs/Web/CSS/flexbox",
                            appName: "Safari", text: text, createdAt: Date().addingTimeInterval(-2 * 86_400),
                            questions: QuestionGenerator.make(title: "Basic concepts of flexbox", text: text))
        lesson.summary = QuestionGenerator.digest(title: lesson.title, text: text).summary
        lesson.savedByHand = true
        center.insertForTesting(lesson)
        var other = Lesson(key: "b", title: "How HTTP caching works", url: "https://web.dev/articles/http-cache", appName: "Helium",
                           text: text, createdAt: Date(), questions: lesson.questions)
        other.history = [ReviewResult(date: Date(), score: 0.9)]
        other.schedule.record(score: 0.9, at: Date())
        other.schedule.record(score: 0.9, at: Date())
        center.insertForTesting(other)
        center.insertForTesting(Lesson(key: "c", title: "Notes on the Phonon TTS runtime", appName: "TextEdit", text: text,
                                       createdAt: Date(), questions: lesson.questions))
        lesson = center.lessons[0]
        let session = Session(lessons: [lesson], center: center)
        let size = CGSize(width: 640, height: 720)

        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            snap(ReviewRoot(center: center, state: ReviewState(center: center)), size: CGSize(width: 640, height: 1100), dark: dark,
                 to: dir.appendingPathComponent("home\(suffix).png"))
            for (i, q) in lesson.questions.enumerated() {
                let name = "\(i)-\(q.kind.rawValue)"
                let preset: CardView.Preset
                switch q.kind {
                case .cloze: preset = .init(typed: String(q.answer.prefix(4)))
                case .choice: preset = .init(chosen: (q.answerIndex + 1) % q.options.count)
                case .explain: preset = .init(typed: "Flexbox lays items out along one axis at a time.",
                                              grade: .init(score: 0.6, feedback: "Good start: you named the one-dimensional idea. Add how flex-direction sets the main axis.",
                                                           missed: Array(q.keyPoints.suffix(2)), byGemini: true))
                }
                session.cardIndex = i
                session.scores = Array(repeating: 1, count: i)
                session.flipped = false
                snap(sessionPage(session, center, q, preset), size: size, dark: dark, to: dir.appendingPathComponent("card\(name)\(suffix).png"))
                session.flipped = true
                session.scores.append(q.kind == .explain ? 0.6 : 0)
                snap(sessionPage(session, center, q, preset), size: size, dark: dark, to: dir.appendingPathComponent("card\(name)-back\(suffix).png"))
            }
            session.finished = Date().addingTimeInterval(3 * 86_400)
            session.scores = [1, 1, 0, 1, 1, 0, 0.6]
            snap(SessionView(session: session, center: center, onExit: {}).background(Backdrop()), size: size, dark: dark,
                 to: dir.appendingPathComponent("summary\(suffix).png"))
            session.finished = nil
            snap(ToastView(count: 2, titles: ["Basic concepts of flexbox", "How HTTP caching works"], onReview: {}, onLater: { _ in }, onClose: {})
                    .background(Color(nsColor: dark ? .black : .lightGray)), size: CGSize(width: 420, height: 170), dark: dark,
                 to: dir.appendingPathComponent("toast\(suffix).png"))
        }
    }

    private static func sessionPage(_ session: Session, _ center: ReviewCenter, _ q: ReviewQuestion, _ preset: CardView.Preset) -> some View {
        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                ProgressDots(count: session.lesson.questions.count, current: session.cardIndex, scores: session.scores)
                    .padding(.horizontal, 28).padding(.top, 40)
                Spacer(minLength: 16)
                Deck(remaining: session.lesson.questions.count - session.cardIndex - 1) {
                    CardView(session: session, center: center, question: q, preset: preset)
                }
                .padding(.horizontal, 28)
                Spacer(minLength: 28)
            }
        }
    }

    private static func snap<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
