import AppKit
import SwiftUI
import HoverReadCore

/// Shared state between the bar's SwiftUI view and the app.
@MainActor
final class ActionBarModel: ObservableObject {
    @Published var selection: CapturedSelection?
    @Published var filter: FilterMode = .smart
    @Published var showPreview = false
    /// Detected language of the selection, which decides the voice list shown.
    @Published var language = "en"
    /// How tables are read, mirrored from the voice settings so the preview matches what is spoken.
    @Published var tableStyle: HoverReadCore.TableStyle = .withHeaders
    /// What happened when you saved the selection for review, shown on the cards button for a moment.
    @Published var reviewNote: String?
    /// What happened when you added the selection to your notes, shown in place of the note button.
    @Published var noteSaved: String?
    /// A line under the buttons: "Skimming with Apple Intelligence…", or what went wrong.
    @Published var status: String?
    @Published var busy = false
    /// The selection looks like programming, so it can become an exercise.
    @Published var canPractice = false
    /// What happened when you pressed Practice, shown in place of its button.
    @Published var practiceNote: String?

    /// Long enough for a skim to save time, and not a skim already.
    var canSkim: Bool {
        guard let sel = selection else { return false }
        return sel.skim == nil && sel.text.split(whereSeparator: \.isWhitespace).count >= 200
    }

    /// The reading plan, one spoken part per line, so you can see how it will be phrased.
    var preview: String {
        guard let text = selection?.text else { return "" }
        let options = ReadingOptions(mode: filter, tableStyle: tableStyle, pauseScale: 1, language: language)
        return SpeechPlanner.plan(text, options: options).map { segment in
            switch segment.kind {
            case .heading: return "▸ " + segment.text
            case .listItem: return "• " + segment.text
            case .tableIntro, .tableRow: return "▦ " + segment.text
            default: return segment.text
            }
        }.joined(separator: "\n")
    }
}

/// A small floating bar next to the highlight. It never takes focus from the app you're reading in.
@MainActor
final class ActionBar {
    let model = ActionBarModel()
    private let panel: NSPanel
    private let speech: SpeechController
    private var watchTimer: Timer?
    private var awaySince: Date?
    /// Saves the selection as a review lesson; returns a short note ("Saved for review").
    var onSaveForReview: (CapturedSelection) -> String = { _ in "" }
    /// Called when you press Speak, so listening to an article can make it a lesson.
    var onSpeak: (CapturedSelection) -> Void = { _ in }
    /// Smart skim of the selection.
    var onSkim: (CapturedSelection) -> Void = { _ in }
    /// Adds the selection to the notes; returns a short note ("Added to Notes").
    var onAddNote: (CapturedSelection) -> String = { _ in "" }
    /// Opens Ask Gemini for the selection.
    var onAsk: (CapturedSelection) -> Void = { _ in }
    /// Starts making a practice exercise; returns a short note ("Making an exercise…").
    var onPractice: (CapturedSelection) -> String = { _ in "" }

    init(speech: SpeechController) {
        self.speech = speech
        let voices = speech.voices
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let view = ActionBarView(model: model, speech: speech, voices: voices,
                                 onSpeak: { [weak self] in self?.speak() },
                                 onVoiceChange: { [weak self] in
                                     self?.speak()
                                     DispatchQueue.main.async { self?.fitToContent() } // the voice name's width changed
                                 },
                                 onStop: { [weak self] in self?.speech.stop() },
                                 onSaveForReview: { [weak self] in self?.saveForReview() },
                                 onSkim: { [weak self] in if let sel = self?.model.selection { self?.onSkim(sel) } },
                                 onAddNote: { [weak self] in self?.addNote() },
                                 onAsk: { [weak self] in
                                     guard let self, let sel = self.model.selection else { return }
                                     self.hide()
                                     self.onAsk(sel)
                                 },
                                 onPractice: { [weak self] in self?.practice() },
                                 onResize: { [weak self] in self?.fitToContent() })
        panel.contentView = FirstClickHostingView(rootView: view)
    }

    var isVisible: Bool { panel.isVisible }
    var currentText: String? { isVisible ? model.selection?.text : nil }

    func show(_ selection: CapturedSelection) {
        model.selection = selection
        model.showPreview = false
        model.reviewNote = nil
        model.noteSaved = nil
        model.practiceNote = nil
        model.canPractice = PracticeDetector.looksLikeCode(String(selection.text.prefix(20_000)), url: selection.url)
        model.status = nil
        model.busy = false
        model.tableStyle = speech.voices.tableStyle
        model.language = TextChunker.language(of: SmartFilter.apply(String(selection.text.prefix(2000)), mode: .smart))
        fitToContent(anchorAtPointer: true)
        panel.orderFrontRegardless()
        startWatchingPointer()
    }

    func hide() {
        panel.orderOut(nil)
        watchTimer?.invalidate()
        watchTimer = nil
        awaySince = nil
    }

    func speak() {
        guard let text = model.selection?.text else { return }
        let sel = model.selection
        speech.speak(text, filter: model.filter, locator: sel?.locator,
                     title: sel?.pageTitle ?? sel?.label ?? sel?.appName, isSkim: sel?.skim != nil)
        if let sel { onSpeak(sel) }
    }

    private func saveForReview() {
        guard let sel = model.selection else { return }
        model.reviewNote = onSaveForReview(sel)
        DispatchQueue.main.async { self.fitToContent() }
    }

    private func practice() {
        guard let sel = model.selection else { return }
        model.practiceNote = onPractice(sel)
        DispatchQueue.main.async { self.fitToContent() }
    }

    private func addNote() {
        guard let sel = model.selection else { return }
        model.noteSaved = onAddNote(sel)
        DispatchQueue.main.async { self.fitToContent() }
    }

    // MARK: - Layout

    private func fitToContent(anchorAtPointer: Bool = false) {
        guard let content = panel.contentView else { return }
        let size = content.fittingSize
        var origin: CGPoint
        if anchorAtPointer || !panel.isVisible {
            let mouse = NSEvent.mouseLocation
            origin = CGPoint(x: mouse.x + 12, y: mouse.y - size.height - 14)
            let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
            if origin.x + size.width > visible.maxX { origin.x = visible.maxX - size.width - 4 }
            if origin.y < visible.minY { origin.y = mouse.y + 14 }
        } else {
            // Keep the top edge in place when the preview opens or closes.
            origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
        }
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    /// Shows a status line under the buttons (nil removes it).
    func setStatus(_ text: String?, busy: Bool = false) {
        model.status = text
        model.busy = busy
        DispatchQueue.main.async { self.fitToContent() }
    }

    /// Hides the bar once the pointer has been away from both the bar and the highlight for a moment.
    private func startWatchingPointer() {
        watchTimer?.invalidate()
        awaySince = nil
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }
    }

    private func checkPointer() {
        let mouse = NSEvent.mouseLocation
        var near = panel.frame.insetBy(dx: -24, dy: -24).contains(mouse)
        if let b = model.selection?.bounds {
            near = near || SelectionMonitor.cocoaRect(fromAX: b).insetBy(dx: -12, dy: -12).contains(mouse)
        }
        if near { awaySince = nil; return }
        let since = awaySince ?? Date()
        awaySince = since
        let grace: TimeInterval = model.showPreview || model.busy ? 4 : (model.status != nil ? 3 : 1.5)
        if Date().timeIntervalSince(since) > grace { hide() }
    }
}

/// Lets the first click on a button act even though the panel never becomes key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct ActionBarView: View {
    @ObservedObject var model: ActionBarModel
    @ObservedObject var speech: SpeechController
    @ObservedObject var voices: VoiceSettings
    let onSpeak: () -> Void
    let onVoiceChange: () -> Void
    let onStop: () -> Void
    let onSaveForReview: () -> Void
    let onSkim: () -> Void
    let onAddNote: () -> Void
    let onAsk: () -> Void
    let onPractice: () -> Void
    let onResize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                if let label = model.selection?.label {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 190, alignment: .leading)
                        .padding(.leading, 6)
                        .padding(.trailing, 2)
                        .help(model.selection?.detail ?? label)
                }
                if speech.isSpeaking {
                    BarButton(title: "Stop", symbol: "stop.fill", action: onStop)
                } else {
                    BarButton(title: "Speak", symbol: "play.fill", action: onSpeak)
                }
                Divider().frame(height: 16).padding(.horizontal, 2)
                VoiceSwitcher(language: model.language, voices: voices, onChange: onVoiceChange)
                Divider().frame(height: 16).padding(.horizontal, 2)
                if let saved = model.noteSaved {
                    Label(saved, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                } else {
                    BarButton(title: nil, symbol: "note.text.badge.plus",
                              help: "Add to Note: save this passage to your notes", action: onAddNote)
                }
                BarButton(title: nil, symbol: "bubble.left.and.text.bubble.right",
                          help: "Ask Gemini about this passage (sends it to Google)", action: onAsk)
                if let note = model.reviewNote {
                    Label(note, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                } else {
                    BarButton(title: nil, symbol: "rectangle.stack.badge.plus",
                              help: "Save for review: makes flashcards from this and reminds you to review them", action: onSaveForReview)
                }
                if let note = model.practiceNote {
                    Label(note, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                } else if model.canPractice {
                    BarButton(title: nil, symbol: "chevron.left.forwardslash.chevron.right",
                              help: "Practice: turns this into a coding exercise, made in the background (sends the passage to Google)", action: onPractice)
                }
                if model.canSkim {
                    BarButton(title: nil, symbol: "sparkles",
                              help: "Smart skim (⌃⌥S): pick the passages worth reading, mark them on the page and read just those", action: onSkim)
                        .disabled(model.busy)
                }
                BarButton(title: nil, symbol: model.showPreview ? "chevron.up" : "text.alignleft",
                          help: "Preview what will be spoken") {
                    model.showPreview.toggle()
                    DispatchQueue.main.async(execute: onResize)
                }
            }
            .padding(4)

            if let status = model.status {
                Divider()
                HStack(spacing: 6) {
                    if model.busy { ProgressView().controlSize(.mini) }
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 304, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }

            if model.showPreview {
                Divider()
                ScrollView {
                    Text(model.preview.isEmpty ? "Nothing to speak after filtering." : model.preview)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(width: 320, height: 140)
                if let detail = model.selection?.detail {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 304, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 2)
                }
                if let sel = model.selection {
                    Text("\(sel.appName) · \(sel.source == .clipboard ? "via ⌘C" : "via Accessibility") · \(VoiceSettings.languageNames[model.language] ?? model.language) · \(model.filter.rawValue) filter")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
            if speech.isSpeaking {
                Divider()
                NowReading(speech: speech, voices: voices)
            }
        }
        .fixedSize()
        .onChange(of: speech.isSpeaking) { _, _ in DispatchQueue.main.async(execute: onResize) }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator, lineWidth: 0.5))
    }
}

/// The sentence being read, with the current word marked, how far through the text it is,
/// and buttons to skip sections and change speed.
struct NowReading: View {
    @ObservedObject var speech: SpeechController
    @ObservedObject var voices: VoiceSettings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { _ in
            let now = speech.nowPlaying()
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 0) {
                    ProgressView(value: now?.progress ?? 0)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                    if speech.canSkip {
                        BarButton(title: nil, symbol: "backward.end.fill", help: "Previous section (⌃⌥[)") { speech.skip(sections: -1) }
                        BarButton(title: nil, symbol: "forward.end.fill", help: "Next section (⌃⌥])") { speech.skip(sections: 1) }
                        BarButton(title: nil, symbol: "tortoise.fill", help: "Slower") { speech.stepPace(-1) }
                            .disabled(voices.pace == .slower)
                        Text(Self.speedLabel(voices.pace))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44)
                            .help("Speed: \(voices.pace.title)")
                        BarButton(title: nil, symbol: "hare.fill", help: "Faster") { speech.stepPace(1) }
                            .disabled(voices.pace == .faster)
                    }
                }
                Text(now.map(Self.marked) ?? AttributedString("Starting…"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(width: 304, height: 32, alignment: .topLeading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    static func speedLabel(_ pace: Pace) -> String {
        switch pace {
        case .slower: return "Slow"
        case .normal: return "Normal"
        case .quick: return "Quick"
        case .faster: return "Fast"
        }
    }

    /// The sentence with the word being said in the accent colour.
    static func marked(_ now: SpeechController.NowPlaying) -> AttributedString {
        var text = AttributedString(now.sentenceText)
        if let word = now.word, let inSentence = now.chunkText.range(of: now.sentenceText),
           word.lowerBound >= inSentence.lowerBound, word.upperBound <= inSentence.upperBound {
            let start = now.chunkText.distance(from: inSentence.lowerBound, to: word.lowerBound)
            let length = now.chunkText.distance(from: word.lowerBound, to: word.upperBound)
            let lo = text.index(text.startIndex, offsetByCharacters: start)
            let hi = text.index(lo, offsetByCharacters: length)
            text[lo..<hi].foregroundColor = .accentColor
            text[lo..<hi].font = .system(size: 12, weight: .semibold)
        }
        return text
    }
}

struct BarButton: View {
    let title: String?
    let symbol: String
    var help: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if let title { Text(title).font(.system(size: 12, weight: .medium)) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovering ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? title ?? "")
        .accessibilityLabel(title ?? help ?? "")
    }
}

/// ‹ Voice name › : arrows step through the voices for the selection's language and re-read at once;
/// the name opens the full list.
private struct VoiceSwitcher: View {
    let language: String
    @ObservedObject var voices: VoiceSettings
    let onChange: () -> Void

    var body: some View {
        let current = voices.voice(for: language)
        HStack(spacing: 0) {
            BarButton(title: nil, symbol: "chevron.left", help: "Previous voice") {
                voices.step(-1, language: language); onChange()
            }
            Menu {
                let all = voices.voices(for: language)
                ForEach(["", "female", "male"], id: \.self) { gender in
                    let group = all.filter { $0.gender == gender }
                    if !group.isEmpty {
                        Section(gender.isEmpty ? "Model" : gender.capitalized) {
                            ForEach(group) { v in
                                Button {
                                    voices.select(v); onChange()
                                } label: {
                                    Text(v.id == current.id ? "✓ \(v.name)" : v.name)
                                    Text(v.detail.isEmpty ? v.description : "\(v.detail) — \(v.description)")
                                }
                            }
                        }
                    }
                }
            } label: {
                Text(current.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 4)
            .help("\(VoiceSettings.languageNames[language] ?? language) voice: \(current.description)")
            BarButton(title: nil, symbol: "chevron.right", help: "Next voice") {
                voices.step(1, language: language); onChange()
            }
        }
    }
}
