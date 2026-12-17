import AppKit
import SwiftUI
import HoverReadCore

/// Turns Gemini's Markdown into text for SwiftUI: inline styles kept, headings made bold, line breaks kept.
enum GeminiMarkdown {
    static func render(_ markdown: String) -> AttributedString {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let text = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? "" : "**\(text)**"
            }
            if trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") {
                let indent = line.prefix(while: { $0 == " " })
                return indent + "• " + trimmed.dropFirst(2)
            }
            return String(line)
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        let joined = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: joined, options: options)) ?? AttributedString(joined)
    }
}

@MainActor
final class AskModel: ObservableObject {
    enum Stage { case needsKey, needsConsent, ready }

    @Published var stage: Stage = .ready
    @Published var passage = ""
    @Published var source: String?
    /// Finished questions and answers in this conversation.
    @Published var exchanges: [NoteExchange] = []
    @Published var question = ""
    /// The question being answered right now, and the answer so far.
    @Published var asking: String?
    @Published var answer = ""
    @Published var problem: String?
    @Published var savedNote: String?
    @Published var keyDraft = ""
    @Published var keyProblem: String?

    /// The note this conversation belongs to, once saved (or when asked from the notes window).
    var noteID: UUID?
    /// How many of `exchanges` are already saved in that note.
    var savedCount = 0
    var selection: CapturedSelection?
    /// A question waiting for the one-time consent or the key.
    var pending: String?
    var task: Task<Void, Never>?

    var busy: Bool { asking != nil }

    static var consentGiven: Bool {
        get { UserDefaults.standard.bool(forKey: "geminiAskConsent") }
        set { UserDefaults.standard.set(newValue, forKey: "geminiAskConsent") }
    }
}

/// A floating panel to ask Gemini about a passage. It takes key focus for typing, but never activates
/// HoverRead, so the app you're reading in stays in front.
@MainActor
final class AskPanel: NSObject, NSWindowDelegate {
    let model = AskModel()
    private var panel: NSPanel?
    private let speech: SpeechController
    /// Saves the conversation: to the note it came from, or as a new note. Returns a short message.
    var onSave: (AskModel) -> String = { _ in "" }
    var speakFilter: () -> FilterMode = { .smart }

    init(speech: SpeechController) {
        self.speech = speech
        super.init()
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// Opens the panel for a passage. `quick` sends a prompt at once (from the bar's menu).
    func show(passage: String, source: String?, selection: CapturedSelection?, noteID: UUID?,
              history: [NoteExchange] = [], quick: GeminiAsk.QuickPrompt? = nil) {
        model.task?.cancel()
        model.passage = passage
        model.source = source
        model.selection = selection
        model.noteID = noteID
        model.exchanges = history
        model.savedCount = history.count
        model.question = ""
        model.asking = nil
        model.answer = ""
        model.problem = nil
        model.savedNote = nil
        model.pending = nil
        model.keyProblem = nil
        updateStage()
        let p = panel ?? makePanel()
        if !p.isVisible { place(p) }
        p.makeKeyAndOrderFront(nil)
        if let quick { ask(quick.question(language: Self.readerLanguage), title: quick.title) }
    }

    func close() {
        model.task?.cancel()
        panel?.orderOut(nil)
    }

    private func updateStage() {
        if GeminiClient.apiKey() == nil { model.stage = .needsKey }
        else if !AskModel.consentGiven { model.stage = .needsConsent }
        else { model.stage = .ready }
    }

    // MARK: - Asking

    /// `title` is what the conversation shows for a quick prompt ("Explain") instead of its full wording.
    func ask(_ question: String, title: String? = nil) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !model.busy else { return }
        updateStage()
        guard model.stage == .ready else { model.pending = q; return }
        model.question = ""
        model.problem = nil
        model.savedNote = nil
        model.asking = title ?? q
        model.answer = ""
        let body = GeminiAsk.request(passage: model.passage, source: model.source, history: model.exchanges, question: q,
                                     model: GeminiClient.model)
        model.task = Task { [weak self] in
            var stop: String?
            do {
                for try await event in GeminiClient.stream(body) {
                    guard let self else { return }
                    switch event {
                    case .text(let t): self.model.answer += t
                    case .stopped(let reason): stop = reason
                    case .error(let m): self.model.problem = m
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self?.model.problem = Self.explain(error)
                    if case GeminiError.noKey = error { self?.model.stage = .needsKey }
                }
            }
            guard let self else { return }
            let cancelled = Task.isCancelled
            if let stop { self.model.problem = GeminiAsk.describe(stop: stop) }
            if !self.model.answer.isEmpty, let asked = self.model.asking {
                // A stopped answer is kept, marked as cut short.
                self.model.exchanges.append(NoteExchange(question: asked, answer: self.model.answer + (cancelled ? " …" : "")))
            } else if self.model.problem == nil, !cancelled {
                self.model.problem = "Gemini sent an empty answer. Try asking again."
            }
            self.model.asking = nil
            self.model.answer = ""
        }
    }

    func stopAnswer() { model.task?.cancel() }

    func giveConsent() {
        AskModel.consentGiven = true
        model.stage = .ready
        if let q = model.pending { model.pending = nil; ask(q) }
    }

    func saveKey() {
        let key = model.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count >= 20, !key.contains(" ") else { model.keyProblem = "That doesn't look like an API key."; return }
        guard GeminiClient.saveKey(key) else { model.keyProblem = "The Keychain refused to store the key."; return }
        model.keyDraft = ""
        model.keyProblem = nil
        updateStage()
        if model.stage == .ready, let q = model.pending { model.pending = nil; ask(q) }
    }

    func save() { model.savedNote = onSave(model) }

    func copyLast() {
        guard let last = model.exchanges.last else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.answer, forType: .string)
    }

    func speakLast() {
        guard let last = model.exchanges.last else { return }
        speech.speak(last.answer, filter: speakFilter(), title: "Gemini answer")
    }

    // MARK: - Helpers

    /// The reader's language in English ("German"), for Translate.
    static var readerLanguage: String {
        let code = Locale.preferredLanguages.first.map { Locale(identifier: $0).language.languageCode?.identifier ?? "en" } ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }

    nonisolated static func explain(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "You're offline. Gemini needs a network connection."
            case .timedOut: return "Gemini took too long to answer. Try again."
            default: return "Couldn't reach Gemini: \(url.localizedDescription)"
            }
        }
        if case GeminiError.http(let code, let message) = error {
            if code == 400, message.localizedCaseInsensitiveContains("API key") { return "Gemini refused the API key. Replace it from the menu: Ask Gemini → API key…" }
            if code == 404 { return "Gemini has no model “\(GeminiClient.model)”. Change it from the menu: Ask Gemini → Model…" }
            if code == 429 { return "Gemini's quota for this key is used up for now. Try again in a minute." }
        }
        return error.localizedDescription
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 500),
                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.title = "Ask Gemini"
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.minSize = CGSize(width: 360, height: 320)
        p.delegate = self
        p.setFrameAutosaveName("HoverReadAsk")
        p.contentView = NSHostingView(rootView: AskView(model: model, panel: self))
        panel = p
        return p
    }

    /// Next to the pointer the first time; afterwards where you last left it.
    private func place(_ p: NSPanel) {
        if p.setFrameUsingName("HoverReadAsk") { return }
        let mouse = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var origin = CGPoint(x: mouse.x + 20, y: mouse.y - p.frame.height / 2)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - p.frame.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - p.frame.height - 8)
        p.setFrameOrigin(origin)
    }

    func windowWillClose(_ notification: Notification) { model.task?.cancel() }
}

// MARK: - View

private struct AskView: View {
    @ObservedObject var model: AskModel
    let panel: AskPanel
    @FocusState private var focused: Bool
    @State private var passageOpen = false

    var body: some View {
        VStack(spacing: 0) {
            passageHeader
            Divider()
            switch model.stage {
            case .needsKey: keySetup
            case .needsConsent: consent
            case .ready: conversation
            }
        }
        .frame(minWidth: 360, minHeight: 320)
        .background(.regularMaterial)
        .onExitCommand { panel.close() }
    }

    private var passageHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(model.source.map { "From \($0)" } ?? "Passage", systemImage: "text.quote")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(model.passage.split(whereSeparator: \.isWhitespace).count) words")
                    .font(.caption).foregroundStyle(.tertiary)
                Button { passageOpen.toggle() } label: {
                    Image(systemName: passageOpen ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless)
                .help(passageOpen ? "Show less" : "Show the whole passage")
            }
            if passageOpen {
                ScrollView {
                    Text(model.passage)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } else {
                Text(model.passage.split(whereSeparator: \.isNewline).joined(separator: " "))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.exchanges.isEmpty && !model.busy {
                            quickPrompts
                        }
                        ForEach(Array(model.exchanges.enumerated()), id: \.offset) { _, e in
                            ExchangeView(exchange: e)
                        }
                        if let asking = model.asking {
                            ExchangeView(exchange: NoteExchange(question: asking, answer: model.answer.isEmpty ? "…" : model.answer))
                        }
                        if let problem = model.problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(12)
                }
                .onChange(of: model.answer) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: model.exchanges.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if !model.exchanges.isEmpty && !model.busy { answerActions }
            Divider()
            inputRow
        }
        .onAppear { focused = true }
    }

    private var quickPrompts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask anything about the passage, or start with:").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(GeminiAsk.QuickPrompt.allCases, id: \.self) { p in
                    Button { panel.ask(p.question(language: AskPanel.readerLanguage), title: p.title) } label: {
                        Label(p.title, systemImage: p.symbol)
                    }
                    .controlSize(.regular)
                }
            }
        }
    }

    private var answerActions: some View {
        HStack(spacing: 8) {
            Button { panel.copyLast() } label: { Label("Copy", systemImage: "doc.on.doc") }
                .help("Copy the last answer")
            Button { panel.speakLast() } label: { Label("Speak", systemImage: "play.fill") }
                .help("Read the last answer aloud")
            Button { panel.save() } label: {
                Label(model.noteID == nil ? "Save to Notes" : "Save to note", systemImage: "note.text.badge.plus")
            }
            .help("Save the passage with these questions and answers to your notes")
            if let saved = model.savedNote {
                Label(saved, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField(model.exchanges.isEmpty ? "Ask about this passage…" : "Ask a follow-up…", text: $model.question, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { panel.ask(model.question) }
                .disabled(model.busy)
            if model.busy {
                Button { panel.stopAnswer() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.borderless).help("Stop")
            } else {
                Button { panel.ask(model.question) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .disabled(model.question.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Ask (Return)")
            }
        }
        .padding(10)
    }

    // MARK: Consent and key

    private var consent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("This passage will be sent to Google", systemImage: "network").font(.headline)
            Text("Ask Gemini sends the passage you highlighted and your question to Google's Gemini API, using your own API key. Everything else in HoverRead stays on your Mac. You'll only see this once.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { panel.close() }.keyboardShortcut(.cancelAction)
                Button("Continue") { panel.giveConsent() }.keyboardShortcut(.defaultAction)
            }
            Spacer()
        }
        .padding(16)
    }

    private var keySetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Gemini needs your API key", systemImage: "key").font(.headline)
            Text("Create a free key in Google AI Studio and paste it here. HoverRead keeps it in your Keychain as GEMINI_API_KEY: never in a file, never logged.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Link("Get a key at aistudio.google.com/apikey", destination: URL(string: "https://aistudio.google.com/apikey")!)
                .font(.callout)
            SecureField("API key", text: $model.keyDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { panel.saveKey() }
            if let problem = model.keyProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { panel.close() }.keyboardShortcut(.cancelAction)
                Button("Save Key") { panel.saveKey() }.keyboardShortcut(.defaultAction)
                    .disabled(model.keyDraft.isEmpty)
            }
            Spacer()
        }
        .padding(16)
    }
}

// MARK: - Developer snapshots

@MainActor
enum AskSnapshots {
    static func render(to dir: URL) {
        let panel = AskPanel(speech: SpeechController(voices: VoiceSettings()))
        let m = panel.model
        m.passage = "| Model | Size | Speed |\n|---|---|---|\n| Phonon 40m | 71 MB (q8) | 18× real time |\n\nPhonon runs on the CPU of an M2 and streams 24 kHz audio in chunks, so speech starts before synthesis ends."
        m.source = "Safari · Phonon benchmarks"
        let size = CGSize(width: 440, height: 520)
        for dark in [false, true] {
            let s = dark ? "-dark" : ""
            m.stage = .ready
            m.exchanges = []
            m.asking = nil
            Snapshot.png(AskView(model: m, panel: panel), size: size, dark: dark, to: dir.appendingPathComponent("ask-start\(s).png"))
            m.exchanges = [NoteExchange(question: "Explain", answer: "## In short\nPhonon is a **small** text-to-speech model.\n\n- It needs only *71 MB* with q8 weights.\n- It speaks about `18×` faster than real time on an M2.\n\nBecause audio is streamed, the first words play almost at once.")]
            m.asking = "Is that fast enough for long articles?"
            m.answer = "Yes. At 18× real time, a ten-minute article is synthesized in"
            Snapshot.png(AskView(model: m, panel: panel), size: size, dark: dark, to: dir.appendingPathComponent("ask-streaming\(s).png"))
            m.asking = nil
            m.answer = ""
            m.savedNote = "Saved to Notes"
            Snapshot.png(AskView(model: m, panel: panel), size: size, dark: dark, to: dir.appendingPathComponent("ask-answered\(s).png"))
            m.savedNote = nil
            m.stage = .needsConsent
            Snapshot.png(AskView(model: m, panel: panel), size: size, dark: dark, to: dir.appendingPathComponent("ask-consent\(s).png"))
            m.stage = .needsKey
            m.keyProblem = "That doesn't look like an API key."
            Snapshot.png(AskView(model: m, panel: panel), size: size, dark: dark, to: dir.appendingPathComponent("ask-key\(s).png"))
            m.keyProblem = nil
        }
        m.stage = .ready
        m.exchanges = []
        m.problem = "You're offline. Gemini needs a network connection."
        Snapshot.png(AskView(model: m, panel: panel), size: size, dark: false, to: dir.appendingPathComponent("ask-offline.png"))
    }
}
