import AppKit
import Combine
import HoverReadCore

/// Highlights, on screen, the sentence being read, like a highlighter pen following along.
/// Matches spoken sentences to the captured text (`TextAligner`), asks the app where that text
/// is (`TextLocator`), and draws over it in a click-through window. Optionally scrolls web
/// pages so the sentence stays in view.
///
/// Marks show only on the page the text came from: switching to another app, window or browser
/// tab hides them, and coming back shows them again.
///
/// After a smart skim it also keeps the picked passages softly marked, until Esc, another
/// reading, or `clearSkim()`.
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
    /// Sentence index → UTF-16 range in the locator's text.
    private var ranges: [Int: Range<Int>] = [:]
    private var shown: (sentence: Int, range: Range<Int>)?
    private var lastRefresh = Date.distantPast
    private var revealed = -1
    private var currentRects: [CGRect] = []

    /// The passages of the last skim, kept marked on their page.
    private var skim: (locator: TextLocator, ranges: [Range<Int>])?
    private var skimRects: [CGRect] = []
    private var lastSkimRefresh = Date.distantPast

    /// Whether the source page is the one on screen, checked every half second.
    private var onPage = false
    private var lastPageCheck = Date.distantPast
    private var checkedLocator: TextLocator?

    /// Dev checks: told what the marker does.
    var log: ((String) -> Void)?

    init(speech: SpeechController) {
        self.speech = speech
        speech.$isSpeaking.sink { [weak self] speaking in
            DispatchQueue.main.async { if speaking || self?.skim != nil { self?.start() } }
        }.store(in: &cancellables)
        // Look again at once when the user switches apps, rather than at the next check.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.lastPageCheck = .distantPast } }
            .store(in: &cancellables)
    }

    // MARK: - Skim marks

    /// Softly marks `passages` (texts from `locator`'s page, in page order) and keeps them marked.
    func showSkim(_ passages: [String], locator: TextLocator) {
        clearSkim()
        DispatchQueue.global(qos: .userInitiated).async {
            locator.prepare()
            var aligner = TextAligner(source: locator.alignText, window: .max)
            let found = passages.compactMap { aligner.locate($0) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !found.isEmpty else { return }
                    self.skim = (locator, found)
                    self.lastSkimRefresh = .distantPast
                    self.log?("skim: \(found.count) of \(passages.count) passages found on the page")
                    self.start()
                }
            }
        }
    }

    func clearSkim() {
        skim = nil
        skimRects = []
        if !speech.isSpeaking { stop() } else { redraw() }
    }

    var hasSkim: Bool { skim != nil }

    // MARK: - Running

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
        currentRects = []
    }

    private func tick() {
        let speaking = speech.isSpeaking
        if !speaking {
            shown = nil
            currentRects = []
            guard skim != nil else { stop(); return }
        } else if speech.utterance != utterance {
            begin()
        }
        guard isEnabled else { overlay.hide(); return }

        let pageLocator = speaking ? (locator ?? skim?.locator) : skim?.locator
        guard let pageLocator, isOnPage(pageLocator) else { overlay.hide(); return }

        var changed = false
        if speaking, let locator, locator === pageLocator, !ranges.isEmpty { changed = updateCurrent(locator) }
        if let skim, skim.locator === pageLocator, Date().timeIntervalSince(lastSkimRefresh) > 0.5 {
            lastSkimRefresh = Date()
            let visible = skim.locator.visibleFrame()
            skimRects = skim.ranges.flatMap { Self.clip(skim.locator.rects(for: $0), to: visible) }
            changed = true
        }
        if changed || !overlay.isVisible { redraw() }
    }

    private func redraw() {
        if currentRects.isEmpty && skimRects.isEmpty { overlay.hide() } else { overlay.show(current: currentRects, skim: skimRects) }
    }

    /// Whether `locator`'s page is the one on screen (cached for half a second; the app check is instant).
    private func isOnPage(_ locator: TextLocator) -> Bool {
        var pid: pid_t = 0
        AXUIElementGetPid(locator.container, &pid)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { onPage = false; return false }
        if locator !== checkedLocator || Date().timeIntervalSince(lastPageCheck) > 0.5 {
            let was = onPage
            onPage = locator.isShowing()
            checkedLocator = locator
            lastPageCheck = Date()
            if onPage != was {
                log?(onPage ? "source page in front: marks shown" : "another page in front: marks hidden")
                // Measure again on return: the page may have scrolled while away.
                lastRefresh = .distantPast
                lastSkimRefresh = .distantPast
            }
        }
        return onPage
    }

    /// Re-measures the sentence being read when it changes, and now and then (the user may scroll).
    /// Returns whether `currentRects` was updated.
    private func updateCurrent(_ locator: TextLocator) -> Bool {
        guard let now = speech.nowPlaying() else { return false }
        // Announcements ("Table, 3 rows") aren't in the source: keep the last place.
        let target = ranges[now.sentence].map { (now.sentence, $0) } ?? shown
        guard let (sentence, range) = target else { return false }
        let changed = shown?.sentence != sentence
        guard changed || Date().timeIntervalSince(lastRefresh) > 0.3 else { return false }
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
            lastSkimRefresh = .distantPast
        }
        currentRects = Self.clip(rects, to: visible)
        if let log, changed {
            let source = Array(locator.alignText.utf16)
            let matched = range.upperBound <= source.count ? String(decoding: source[range], as: UTF16.self) : "?"
            let fmt = { (r: CGRect) in String(format: "[%.0f,%.0f %.0fx%.0f]", r.minX, r.minY, r.width, r.height) }
            log("sentence \(sentence): \"\(now.sentenceText.prefix(70))\"\n  matched: \"\(matched.prefix(70))\"\n  rects: \(rects.map(fmt).joined(separator: " ")) visible: \(visible.map(fmt) ?? "-") drawn: \(currentRects.count)")
        }
        return true
    }

    private static func clip(_ rects: [CGRect], to visible: CGRect?) -> [CGRect] {
        rects.compactMap { r -> CGRect? in
            guard let visible else { return r }
            let clipped = r.intersection(visible)
            return clipped.isNull || clipped.height < 4 ? nil : clipped
        }
    }

    /// A new utterance: align its sentences to the source, off the main thread.
    private func begin() {
        utterance = speech.utterance
        ranges = [:]
        shown = nil
        revealed = -1
        currentRects = []
        locator = speech.locator
        // Another reading ends the skim's marks, unless it reads that skim.
        if let skim, !(speech.isSkim && speech.locator === skim.locator) { clearSkim() }
        redraw()
        guard let locator else { return }
        let sentences = speech.sentences
        let wide = speech.isSkim
        let u = utterance
        DispatchQueue.global(qos: .userInitiated).async {
            locator.prepare()
            var aligner = wide ? TextAligner(source: locator.alignText, window: .max) : TextAligner(source: locator.alignText)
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

    var isVisible: Bool { panel.isVisible }

    /// Rectangles in AX coordinates (top-left origin of the primary screen): the sentence being
    /// read, and the passages a skim picked.
    func show(current: [CGRect], skim: [CGRect]) {
        let toCocoa = { (r: CGRect) in SelectionMonitor.cocoaRect(fromAX: r).insetBy(dx: -2, dy: -1) }
        let cur = current.map(toCocoa), sk = skim.map(toCocoa)
        let all = cur + sk
        guard let union = all.dropFirst().reduce(all.first, { $0?.union($1) }) else { return hide() }
        let frame = union.insetBy(dx: -2, dy: -3)
        view.marks = cur.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        view.skimMarks = sk.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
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
    var skimMarks: [CGRect] = []

    override func draw(_ dirtyRect: NSRect) {
        // Skim passages: a soft green wash, under the reading mark.
        for mark in skimMarks {
            NSColor.systemGreen.withAlphaComponent(0.13).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 3, yRadius: 3).fill()
        }
        for mark in marks {
            NSColor.systemYellow.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 3, yRadius: 3).fill()
            NSColor.systemOrange.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: mark.minX + 1, y: mark.minY, width: mark.width - 2, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}
