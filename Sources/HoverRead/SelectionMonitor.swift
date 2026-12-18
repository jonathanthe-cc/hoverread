import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Watches the pointer and keyboard, and reports selections worth offering actions for.
///
/// Triggers: resting on a highlight (hover), finishing a highlight (mouse-up after a drag or
/// double/triple click, retried because Chromium and PDF views update their AX data late),
/// Select All from the keyboard (⌘A, or ⌃A where an app binds it to Select All, also retried),
/// and the global hotkey (AX first, then the ⌘C fallback for apps like Zed).
final class SelectionMonitor {
    enum Trigger { case hover, mouseUp, selectAll, hotkey, page }

    var onSelection: ((CapturedSelection, Trigger) -> Void)?
    var onPointerDown: (() -> Void)?
    var onEscape: (() -> Void)?
    /// ⌥⌘R without the Accessibility permission: read the clipboard instead.
    var onClipboard: (() -> Void)?
    /// ⌃⌥[ and ⌃⌥]: previous and next section while listening.
    var onSkip: ((Int) -> Void)?
    /// ⌃⌥S: the page to skim (the front window's article, or the page under the pointer).
    var onSkim: ((CapturedSelection) -> Void)?

    var hoverEnabled = true
    var selectAllEnabled = true
    /// Select All on a web page reads its article (no menus, sidebars, comments or ads).
    var articleOnSelectAll = true
    var dwell: TimeInterval = 0.35

    private let reader = SelectionReader()
    private let clipboard = ClipboardReader()
    private var monitors: [Any] = []
    private var hotKeys: [HotKey] = []
    private var dwellWork: DispatchWorkItem?
    private var lastHoverPoint = CGPoint(x: -1, y: -1)
    private var mouseDownPoint = CGPoint.zero
    private var dragged = false
    private var mouseUpGeneration = 0
    private let mouseUpDelays: [TimeInterval] = [0.08, 0.3, 0.8]

    func start() {
        hotKeys = [
            HotKey(keyCode: kVK_ANSI_R, modifiers: cmdKey | optionKey) { [weak self] in self?.readForHotkey() },
            HotKey(keyCode: kVK_ANSI_A, modifiers: controlKey | optionKey) { [weak self] in self?.readPage() },
            // ⌃⌥C: the PDF chapter (or section) under the pointer.
            HotKey(keyCode: kVK_ANSI_C, modifiers: controlKey | optionKey) { [weak self] in self?.readPage(chapter: true) },
            // ⌃⌥W: the whole article of the front web page, without selecting (and highlighting) the page.
            HotKey(keyCode: kVK_ANSI_W, modifiers: controlKey | optionKey) { [weak self] in self?.readArticle() },
            // ⌃⌥S: smart skim of the front page.
            HotKey(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey) { [weak self] in self?.skimPage() },
            HotKey(keyCode: kVK_ANSI_LeftBracket, modifiers: controlKey | optionKey) { [weak self] in self?.onSkip?(-1) },
            HotKey(keyCode: kVK_ANSI_RightBracket, modifiers: controlKey | optionKey) { [weak self] in self?.onSkip?(1) },
        ]

        add(.mouseMoved) { [weak self] _ in self?.scheduleHover() }
        add(.leftMouseDown) { [weak self] _ in
            guard let self else { return }
            self.mouseDownPoint = NSEvent.mouseLocation
            self.dragged = false
            self.dwellWork?.cancel()
            self.onPointerDown?()
        }
        add(.leftMouseDragged) { [weak self] _ in
            guard let self else { return }
            let p = NSEvent.mouseLocation
            if hypot(p.x - self.mouseDownPoint.x, p.y - self.mouseDownPoint.y) > 4 { self.dragged = true }
        }
        add(.leftMouseUp) { [weak self] event in
            guard let self, self.dragged || event.clickCount >= 2 else { return }
            self.mouseUpGeneration += 1
            self.readWithRetries(.mouseUp, at: Self.pointerAX(), attempt: 0, generation: self.mouseUpGeneration)
        }
        add(.keyDown) { [weak self] event in
            guard let self else { return }
            if event.keyCode == 53 { self.onEscape?(); return } // Esc
            if self.selectAllEnabled, Self.isSelectAll(event) {
                self.dwellWork?.cancel()
                self.mouseUpGeneration += 1
                self.readWithRetries(.selectAll, at: Self.pointerAX(), attempt: 0, generation: self.mouseUpGeneration)
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let front = NSWorkspace.shared.frontmostApplication { reader.enableWebAccessibility(for: front) }
    }

    /// Reads the current selection on demand (menu item), with the ⌘C fallback.
    func readNow() { readForHotkey() }

    /// ⌃⌥A: the page under the pointer (PDFs), the section under the pointer (web pages),
    /// or the visible text of the document. Runs off the main thread: copying a page's tree can take a second.
    /// With `chapter` (⌃⌥C), the whole PDF chapter holding that page.
    func readPage(chapter: Bool = false) {
        guard AXIsProcessTrusted() else { return }
        dwellWork?.cancel()
        let point = Self.pointerAX()
        let reader = reader
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = reader.readPage(at: point, chapter: chapter)
            DispatchQueue.main.async { [weak self] in
                if case .selection(let sel) = outcome { self?.onSelection?(sel, .page) }
            }
        }
    }

    /// The whole article of the web page in the front window (menu item).
    func readArticle() {
        guard AXIsProcessTrusted() else { return }
        let reader = reader
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = reader.readFrontArticle()
            DispatchQueue.main.async { [weak self] in
                if case .selection(let sel) = outcome { self?.onSelection?(sel, .page) }
            }
        }
    }

    /// The article of the front window's web page, read off the main thread (for automatic skims).
    func frontArticle(_ done: @escaping (CapturedSelection?) -> Void) {
        let reader = reader
        DispatchQueue.global(qos: .utility).async {
            if case .selection(let sel) = reader.readFrontArticle() { done(sel) } else { done(nil) }
        }
    }

    /// Captures the page to skim: the front window's article, else the page or visible text under the pointer.
    func skimPage() {
        guard AXIsProcessTrusted() else { NSSound.beep(); return }
        let reader = reader
        let point = Self.pointerAX()
        DispatchQueue.global(qos: .userInitiated).async {
            var outcome = reader.readFrontArticle()
            if case .selection = outcome {} else { outcome = reader.readPage(at: point) }
            DispatchQueue.main.async { [weak self] in
                if case .selection(let sel) = outcome { self?.onSkim?(sel) } else { NSSound.beep() }
            }
        }
    }

    // MARK: - Triggers

    private func scheduleHover() {
        guard hoverEnabled else { return }
        dwellWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.readForHover() }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: work)
    }

    private func readForHover() {
        guard AXIsProcessTrusted() else { return }
        let point = Self.pointerAX()
        guard hypot(point.x - lastHoverPoint.x, point.y - lastHoverPoint.y) > 2 else { return }
        lastHoverPoint = point
        // Only when the pointer is on the highlight itself.
        guard case .selection(let sel) = reader.read(at: point, restoreTables: false),
              let bounds = sel.bounds, bounds.insetBy(dx: -6, dy: -6).contains(point) else { return }
        // Re-read with table restoration now that we know it's wanted.
        if case .selection(let full) = reader.read(at: point, restoreTables: true) {
            onSelection?(full, .hover)
        }
    }

    /// Mouse-up and Select All: apps update their AX selection late, so try again a few times.
    /// Select All reads the frontmost app's focused element, since the pointer may be anywhere.
    private func readWithRetries(_ trigger: Trigger, at point: CGPoint, attempt: Int, generation: Int) {
        guard AXIsProcessTrusted() else { return }
        let delay = attempt == 0 ? mouseUpDelays[0] : mouseUpDelays[attempt] - mouseUpDelays[attempt - 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.mouseUpGeneration else { return } // a newer selection started
            if trigger == .selectAll {
                // Off the main thread: on a web page this copies the page's tree to find the article.
                let reader = self.reader, article = self.articleOnSelectAll
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = reader.readFocused(restoreTables: true, articleOnWeb: article)
                    DispatchQueue.main.async { self.handle(outcome, trigger, point: point, attempt: attempt, generation: generation) }
                }
            } else {
                self.handle(self.reader.read(at: point, restoreTables: true), trigger, point: point, attempt: attempt, generation: generation)
            }
        }
    }

    private func handle(_ outcome: SelectionReader.Outcome, _ trigger: Trigger, point: CGPoint, attempt: Int, generation: Int) {
        guard generation == mouseUpGeneration else { return }
        switch outcome {
        case .selection(let sel):
            onSelection?(sel, trigger)
        case .secure:
            return
        case .nothing:
            if attempt + 1 < mouseUpDelays.count {
                readWithRetries(trigger, at: point, attempt: attempt + 1, generation: generation)
            }
        }
    }

    /// ⌘A, or ⌃A (Select All in some apps and setups), with no other modifiers. Layout-independent.
    static func isSelectAll(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == .command || mods == .control else { return false }
        return event.charactersIgnoringModifiers?.lowercased() == "a"
    }

    private func readForHotkey() {
        guard AXIsProcessTrusted() else { onClipboard?(); return }
        switch reader.read(at: Self.pointerAX(), restoreTables: true) {
        case .selection(let sel):
            onSelection?(sel, .hotkey)
        case .secure:
            return
        case .nothing:
            let app = NSWorkspace.shared.frontmostApplication
            Task { @MainActor in
                guard let text = await self.clipboard.read(),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.onSelection?(CapturedSelection(
                    text: text, bounds: nil,
                    appName: app?.localizedName ?? "Unknown app",
                    bundleID: app?.bundleIdentifier,
                    pid: app?.processIdentifier ?? 0,
                    windowTitle: nil, source: .clipboard), .hotkey)
            }
        }
    }

    // MARK: - Helpers

    private func add(_ mask: NSEvent.EventTypeMask, _ handler: @escaping (NSEvent) -> Void) {
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(m) }
    }

    @objc private func appActivated(_ note: Notification) {
        guard AXIsProcessTrusted(),
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        reader.enableWebAccessibility(for: app)
    }

    /// Pointer in AX coordinates (top-left origin of the primary screen).
    static func pointerAX() -> CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
    }

    /// Converts an AX rectangle to Cocoa screen coordinates (bottom-left origin).
    static func cocoaRect(fromAX r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }
}
