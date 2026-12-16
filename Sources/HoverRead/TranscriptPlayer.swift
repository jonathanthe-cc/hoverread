import AppKit
import Combine
import SwiftUI
import HoverReadCore

/// State shared between the mini player's window and its SwiftUI view.
@MainActor
final class TranscriptModel: ObservableObject {
    @Published var segments: [SpeechController.TranscriptSegment] = []
    @Published var sentences: [String] = []
    @Published var now: SpeechController.NowPlaying?
    @Published var title: String?
    /// A skim's one-line summary, shown above its passages.
    @Published var summary: String?
    @Published var finished = false
    /// A short note after Save or Copy ("Saved for review").
    @Published var note: String?
    @Published var hovering = false
    @Published var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: "transcriptFontSize") }
    }

    static let fontSizes: ClosedRange<Double> = 14...36

    init() {
        let saved = UserDefaults.standard.double(forKey: "transcriptFontSize")
        fontSize = saved == 0 ? 20 : min(max(saved, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
    }

    /// The transcript segment holding the sentence being read.
    var currentSegment: Int? {
        guard let s = now?.sentence else { return nil }
        return segments.first { $0.sentences.contains(s) }?.id
    }
}

/// A floating mini player with the transcript of what is being read, in large type, following
/// along sentence by sentence. It stays put while you switch tabs or apps, so you don't lose
/// your place. Top-right of the screen until you move it; it remembers where you put it.
@MainActor
final class TranscriptPlayer {
    let model = TranscriptModel()
    private let speech: SpeechController
    private let panel: NSPanel
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    /// Closed with ✕: stays closed until the next reading.
    private var dismissedUtterance = -1

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "transcriptPlayer") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "transcriptPlayer")
            if newValue { if speech.isSpeaking { load(); present() } } else { hide() }
        }
    }

    /// Saves what is being read for review; returns a short note.
    var onSave: () -> String = { "" }
    /// Copies what is being read as a note; returns a short note.
    var onCopy: () -> String = { "" }
    /// The skim summary for the reading that just started, if it is a skim.
    var summaryForReading: () -> String? = { nil }

    init(speech: SpeechController) {
        self.speech = speech
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
                        styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 300, height: 180)

        let view = TranscriptView(model: model, speech: speech, voices: speech.voices,
                                  onJump: { [weak speech] i in speech?.jump(toSegment: i) },
                                  onReplay: { [weak speech] in speech?.replay() },
                                  onSave: { [weak self] in self?.flash(self?.onSave() ?? "") },
                                  onCopy: { [weak self] in self?.flash(self?.onCopy() ?? "") },
                                  onClose: { [weak self] in self?.close() })
        panel.contentView = FirstClickHostingView(rootView: view)
        if !panel.setFrameUsingName("HoverReadTranscript") { placeTopRight() }
        panel.setFrameAutosaveName("HoverReadTranscript")

        // Async: the new reading's title and kind are set just after its utterance starts.
        speech.$utterance.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.readingStarted() }
        }.store(in: &cancellables)
        speech.$isSpeaking.sink { [weak self] speaking in
            DispatchQueue.main.async { if !speaking { self?.readingEnded() } }
        }.store(in: &cancellables)
    }

    var isVisible: Bool { panel.isVisible }

    private func placeTopRight() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16))
    }

    private func readingStarted() {
        guard isEnabled, speech.isSpeaking, speech.lastRequest != nil, speech.utterance != dismissedUtterance else { return }
        load()
        present()
    }

    private func load() {
        model.segments = speech.segments
        model.sentences = speech.sentences
        model.title = speech.lastRequest?.title
        model.summary = speech.isSkim ? summaryForReading() : nil
        model.now = nil
        model.finished = false
        model.note = nil
    }

    private func present() {
        guard !model.segments.isEmpty else { return }
        hideWork?.cancel()
        if !panel.isVisible {
            // Make sure it's on a screen (a display may have been unplugged since).
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { placeTopRight() }
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let now = speech.nowPlaying()
        if now != model.now, now != nil { model.now = now }
        let hovering = panel.frame.contains(NSEvent.mouseLocation)
        if hovering != model.hovering { model.hovering = hovering }
    }

    /// Stays a little after the end (with Play again), unless the pointer is on it.
    private func readingEnded() {
        guard !speech.isSpeaking else { return } // a new reading took over
        timer?.invalidate()
        timer = nil
        guard panel.isVisible else { return }
        model.finished = true
        scheduleHide(after: 6)
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.speech.isSpeaking else { return }
                if self.panel.frame.contains(NSEvent.mouseLocation) { self.scheduleHide(after: 3); return }
                self.hide()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func close() {
        dismissedUtterance = speech.utterance
        hide()
    }

    func hide() {
        hideWork?.cancel()
        timer?.invalidate()
        timer = nil
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 },
                                             completionHandler: { [panel] in panel.orderOut(nil) })
    }

    private func flash(_ note: String) {
        guard !note.isEmpty else { return }
        withAnimation { model.note = note }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.model.note == note { withAnimation { self?.model.note = nil } }
        }
    }
}

// MARK: - View

private struct TranscriptView: View {
    @ObservedObject var model: TranscriptModel
    @ObservedObject var speech: SpeechController
    @ObservedObject var voices: VoiceSettings
    let onJump: (Int) -> Void
    let onReplay: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let summary = model.summary {
                (Text("In short: ").font(.system(size: max(12, model.fontSize * 0.62), weight: .semibold))
                    + Text(summary).font(.system(size: max(12, model.fontSize * 0.62))))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                Divider()
            }
            transcript
            Divider()
            footer
        }
        .frame(minWidth: 300, minHeight: 180)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 2) {
            Image(systemName: speech.isSkim || model.summary != nil ? "sparkles" : "waveform")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            Text(model.note ?? model.title ?? "Now reading")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            BarButton(title: nil, symbol: "textformat.size.smaller", help: "Smaller text") {
                model.fontSize = max(TranscriptModel.fontSizes.lowerBound, model.fontSize - 2)
            }
            BarButton(title: nil, symbol: "textformat.size.larger", help: "Larger text") {
                model.fontSize = min(TranscriptModel.fontSizes.upperBound, model.fontSize + 2)
            }
            BarButton(title: nil, symbol: "rectangle.stack.badge.plus",
                      help: "Save for review: makes flashcards from what is being read", action: onSave)
            BarButton(title: nil, symbol: "doc.on.doc", help: "Copy as a note (Markdown)", action: onCopy)
            BarButton(title: nil, symbol: "xmark", help: "Close until the next reading", action: onClose)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: model.fontSize * 0.55) {
                    ForEach(model.segments) { segment in
                        SegmentRow(row: row(for: segment))
                            .equatable()
                            .id(segment.id)
                            .contentShape(Rectangle())
                            .onTapGesture { onJump(segment.id) }
                            .help(speech.canSkip ? "Read from here" : "")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Follow along, unless the pointer is on the window (you may be scrolling back).
            .onChange(of: model.currentSegment) { _, id in
                guard let id, !model.hovering else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.3)) }
            }
            .onChange(of: model.hovering) { _, hovering in
                guard !hovering, let id = model.currentSegment else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.3)) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if speech.isSpeaking {
                BarButton(title: nil, symbol: "stop.fill", help: "Stop (Esc)") { speech.stop() }
            } else {
                BarButton(title: model.finished ? "Play again" : nil, symbol: "play.fill", help: "Read it again from the start", action: onReplay)
            }
            ProgressView(value: model.finished ? 1 : (model.now?.progress ?? 0))
                .progressViewStyle(.linear)
                .controlSize(.mini)
                .padding(.horizontal, 6)
            if speech.canSkip {
                BarButton(title: nil, symbol: "backward.end.fill", help: "Previous section (⌃⌥[)") { speech.skip(sections: -1) }
                BarButton(title: nil, symbol: "forward.end.fill", help: "Next section (⌃⌥])") { speech.skip(sections: 1) }
                BarButton(title: nil, symbol: "tortoise.fill", help: "Slower") { speech.stepPace(-1) }
                    .disabled(voices.pace == .slower)
                Text(NowReading.speedLabel(voices.pace))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44)
                BarButton(title: nil, symbol: "hare.fill", help: "Faster") { speech.stepPace(1) }
                    .disabled(voices.pace == .faster)
            }
        }
        .padding(4)
    }

    private func row(for segment: SpeechController.TranscriptSegment) -> SegmentRow.Row {
        let texts = segment.sentences.filter { model.sentences.indices.contains($0) }.map { model.sentences[$0] }
        var state = SegmentRow.State.ahead
        var current: Int?
        var word: Range<Int>?
        if let now = model.now {
            if segment.sentences.upperBound <= now.sentence { state = .done }
            if segment.sentences.contains(now.sentence) {
                state = .reading
                current = now.sentence - segment.sentences.lowerBound
                word = Self.wordOffsets(now)
            }
        } else if model.finished {
            state = .done
        }
        return SegmentRow.Row(kind: segment.kind, sentences: texts, state: state, current: current, word: word,
                              fontSize: model.fontSize)
    }

    /// The word being said, as character offsets in its sentence.
    static func wordOffsets(_ now: SpeechController.NowPlaying) -> Range<Int>? {
        guard let word = now.word, let inSentence = now.chunkText.range(of: now.sentenceText),
              word.lowerBound >= inSentence.lowerBound, word.upperBound <= inSentence.upperBound else { return nil }
        let start = now.chunkText.distance(from: inSentence.lowerBound, to: word.lowerBound)
        return start..<(start + now.chunkText.distance(from: word.lowerBound, to: word.upperBound))
    }
}

/// One heading, paragraph, list item or table row of the transcript. Equatable, so only the rows
/// whose state changed are drawn again as reading moves on.
private struct SegmentRow: View, Equatable {
    enum State: Equatable { case done, reading, ahead }

    struct Row: Equatable {
        var kind: SpeechSegment.Kind
        var sentences: [String]
        var state: State
        /// Index of the sentence being read, within this row.
        var current: Int?
        var word: Range<Int>?
        var fontSize: Double
    }

    let row: Row

    var body: some View {
        Text(attributed)
            .lineSpacing(row.fontSize * 0.22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, row.state == .reading ? 4 : 0)
            .padding(.horizontal, row.state == .reading ? 6 : 0)
            .background(row.state == .reading ? Color.yellow.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, row.state == .reading ? -6 : 0)
    }

    private var size: Double {
        switch row.kind {
        case .heading: return row.fontSize * 1.12
        case .tableIntro, .tableRow, .note: return row.fontSize * 0.88
        default: return row.fontSize
        }
    }

    private var attributed: AttributedString {
        let weight: Font.Weight = row.kind == .heading ? .bold : .regular
        var out = AttributedString(row.kind == .listItem ? "•  " : "")
        out.font = .system(size: size, weight: weight)
        out.foregroundColor = baseColor(sentence: -1)
        for (i, sentence) in row.sentences.enumerated() {
            var piece = AttributedString((i > 0 ? " " : "") + sentence)
            piece.font = .system(size: size, weight: weight)
            piece.foregroundColor = baseColor(sentence: i)
            if i == row.current, let word = row.word {
                let offset = i > 0 ? 1 : 0
                let chars = piece.characters
                if word.upperBound + offset <= chars.count {
                    let lo = chars.index(chars.startIndex, offsetBy: word.lowerBound + offset)
                    let hi = chars.index(lo, offsetBy: word.count)
                    piece[lo..<hi].foregroundColor = .accentColor
                    piece[lo..<hi].font = .system(size: size, weight: .semibold)
                }
            }
            out += piece
        }
        return out
    }

    /// Read text fades back; the sentence being read is full strength; what's ahead is in between.
    private func baseColor(sentence i: Int) -> Color {
        switch row.state {
        case .done: return .primary.opacity(0.38)
        case .ahead: return .primary.opacity(0.75)
        case .reading:
            guard let current = row.current, i >= 0 else { return .primary }
            return i == current ? .primary : (i < current ? .primary.opacity(0.38) : .primary.opacity(0.75))
        }
    }
}

// MARK: - Developer snapshots

extension TranscriptPlayer {
    /// `HoverRead --render-transcript <dir>`: draws the mini player mid-skim, light and dark, to PNGs.
    static func renderSnapshots(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let speech = SpeechController(voices: VoiceSettings())
        let parts: [(SpeechSegment.Kind, [String])] = [
            (.heading, ["The flex model"]),
            (.paragraph, ["When elements are laid out as flex items, they are laid out along two axes."]),
            (.listItem, ["The main axis is the axis running in the direction the flex items are laid out in."]),
            (.listItem, ["The cross axis is the axis running perpendicular to the direction the flex items are laid out in."]),
            (.heading, ["Wrapping"]),
            (.paragraph, ["By default, the browser tries to place all the flex items in a single row.", "Flex-wrap lets them break onto new lines instead."]),
        ]
        let model = TranscriptModel()
        var sentences: [String] = []
        for (i, part) in parts.enumerated() {
            model.segments.append(.init(id: i, kind: part.0, sentences: sentences.count..<(sentences.count + part.1.count), firstChunk: i))
            sentences += part.1
        }
        model.sentences = sentences
        model.title = "Flexbox - Learn web development | MDN"
        model.summary = "How flexbox lays items out along a main and a cross axis, and how they wrap, size and align."
        model.fontSize = 20
        let sentence = sentences[3]
        let word = sentence.range(of: "perpendicular")!
        model.now = .init(sentence: 3, sentenceText: sentence, chunkText: sentence, word: word, progress: 0.45)
        for dark in [false, true] {
            let view = TranscriptView(model: model, speech: speech, voices: speech.voices,
                                      onJump: { _ in }, onReplay: {}, onSave: {}, onCopy: {}, onClose: {})
            let size = CGSize(width: 440, height: 380)
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("transcript\(dark ? "-dark" : "").png"))
        }
    }
}
