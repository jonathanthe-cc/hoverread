import AppKit
import Combine
import HoverReadCore

/// Highlights, on screen, the sentence being read, like a highlighter pen following along.
/// Matches spoken sentences to the captured text (`TextAligner`), asks the app where that text
/// is (`TextLocator`), and draws over it in a click-through window. Optionally scrolls web
/// pages so the sentence stays in view.
@MainActor
final class ReadingMarker {
    var isEnabled = true { didSet { if !isEnabled { overlay.hide() } } }
    /// Scroll web pages to keep the sentence being read in view.
    var follows = true

    private let speech: SpeechController
    private let overlay = MarkerOverlay()
    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    private var utterance = -1
    private var locator: TextLocator?
    private var appPID: pid_t = 0
    /// Sentence index → UTF-16 range in the locator's text.
    private var ranges: [Int: Range<Int>] = [:]
    private var shown: (sentence: Int, range: Range<Int>)?
    private var lastRefresh = Date.distantPast
    private var revealed = -1
    /// Dev checks: told what the marker does.
    var log: ((String) -> Void)?

    init(speech: SpeechController) {
        self.speech = speech
        speech.$isSpeaking.sink { [weak self] speaking in
            DispatchQueue.main.async { if speaking { self?.start() } else { self?.stop() } }
        }.store(in: &cancellables)
    }

    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        overlay.hide()
        shown = nil
    }

    private func tick() {
        guard speech.isSpeaking else { stop(); return }
        if speech.utterance != utterance { begin() }
        guard isEnabled, let locator, !ranges.isEmpty else { return }
        // Only over the app being read; another app in front would get a stray highlight.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == appPID else { overlay.hide(); return }
        guard let now = speech.nowPlaying() else { return }

        // Announcements ("Table, 3 rows") aren't in the source: keep the last place.
        let target = ranges[now.sentence].map { (now.sentence, $0) } ?? shown
        guard let (sentence, range) = target else { return }
        let changed = shown?.sentence != sentence
        // Re-measure now and then even on the same sentence: the user may scroll.
        guard changed || Date().timeIntervalSince(lastRefresh) > 0.3 else { return }
        shown = (sentence, range)
        lastRefresh = Date()

        let rects = locator.rects(for: range)
        let visible = locator.visibleFrame()
        if follows, locator.canScroll, revealed != sentence, let first = rects.first, let visible,
           !visible.insetBy(dx: 0, dy: 20).contains(CGPoint(x: first.midX, y: first.midY)) {
            revealed = sentence
            locator.reveal(range)
            log?("  scrolled to sentence \(sentence)")
            lastRefresh = .distantPast // measure again after the scroll
        }
        let onScreen = rects.compactMap { r -> CGRect? in
            guard let visible else { return r }
            let clipped = r.intersection(visible)
            return clipped.isNull || clipped.height < 4 ? nil : clipped
        }
        if onScreen.isEmpty { overlay.hide() } else { overlay.show(onScreen) }
        if let log, changed {
            let source = Array(locator.alignText.utf16)
            let matched = range.upperBound <= source.count ? String(decoding: source[range], as: UTF16.self) : "?"
            let fmt = { (r: CGRect) in String(format: "[%.0f,%.0f %.0fx%.0f]", r.minX, r.minY, r.width, r.height) }
            log("sentence \(sentence): \"\(now.sentenceText.prefix(70))\"\n  matched: \"\(matched.prefix(70))\"\n  rects: \(rects.map(fmt).joined(separator: " ")) visible: \(visible.map(fmt) ?? "-") drawn: \(onScreen.count)")
        }
    }

    /// A new utterance: align its sentences to the source, off the main thread.
    private func begin() {
        utterance = speech.utterance
        ranges = [:]
        shown = nil
        revealed = -1
        overlay.hide()
        locator = speech.locator
        guard let locator else { return }
        AXUIElementGetPid(locator.container, &appPID)
        let sentences = speech.sentences
        let u = utterance
        DispatchQueue.global(qos: .userInitiated).async {
            locator.prepare()
            var aligner = TextAligner(source: locator.alignText)
            var map: [Int: Range<Int>] = [:]
            for (i, sentence) in sentences.enumerated() {
                if let r = aligner.locate(sentence) { map[i] = r }
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.utterance == u else { return }
                    self.ranges = map
                }
            }
        }
    }
}

/// A transparent, click-through window that paints highlighter marks over screen rectangles.
@MainActor
private final class MarkerOverlay {
    private let panel: NSPanel
    private let view = MarkerView()

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = view
    }

    /// `rects` in AX coordinates (top-left origin of the primary screen).
    func show(_ rects: [CGRect]) {
        let cocoa = rects.map { SelectionMonitor.cocoaRect(fromAX: $0).insetBy(dx: -2, dy: -1) }
        guard let union = cocoa.dropFirst().reduce(cocoa.first, { $0?.union($1) }) else { return hide() }
        let frame = union.insetBy(dx: -2, dy: -3)
        view.marks = cocoa.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        let wasVisible = panel.isVisible
        panel.setFrame(frame, display: true)
        view.needsDisplay = true
        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}

private final class MarkerView: NSView {
    var marks: [CGRect] = []

    override func draw(_ dirtyRect: NSRect) {
        for mark in marks {
            NSColor.systemYellow.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 3, yRadius: 3).fill()
            NSColor.systemOrange.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: mark.minX + 1, y: mark.minY, width: mark.width - 2, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}
