import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let reader = AXSelectionReader()
    private let clipboard = ClipboardReader()
    private let panel = ResultPanel()
    private let stats = Stats()
    private var hotKey: HotKey?
    private var monitors: [Any] = []

    // Settings (menu toggles)
    private var hoverEnabled = true
    private var mouseUpEnabled = true
    private var webAccessibilityEnabled = true
    private let dwell: TimeInterval = 0.35

    // Pointer state
    private var dwellWork: DispatchWorkItem?
    private var lastProbePoint = CGPoint(x: -1, y: -1)
    private var mouseDownPoint = CGPoint.zero
    private var dragged = false
    private var lastHoverKey: String?
    private var trustTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusTitle()

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.updateStatusTitle() }
            }
        }

        hotKey = HotKey { [weak self] in self?.probe(.hotkey) }
        installMonitors()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let front = NSWorkspace.shared.frontmostApplication { prepare(front) }
    }

    // MARK: - Event monitors

    private func installMonitors() {
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            self?.mouseMoved()
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            guard let self else { return }
            self.mouseDownPoint = NSEvent.mouseLocation
            self.dragged = false
            self.dwellWork?.cancel()
            self.panel.hide()
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            guard let self else { return }
            let p = NSEvent.mouseLocation
            if hypot(p.x - self.mouseDownPoint.x, p.y - self.mouseDownPoint.y) > 4 { self.dragged = true }
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            guard let self, self.mouseUpEnabled, self.dragged || event.clickCount >= 2 else { return }
            // Give the app a moment to update its selection; probe() retries if it's still not there.
            let point = self.pointerAX()
            DispatchQueue.main.asyncAfter(deadline: .now() + self.mouseUpDelays[0]) {
                self.probe(.mouseUp, at: point)
            }
        }) { monitors.append(m) }
    }

    private func mouseMoved() {
        guard hoverEnabled else { return }
        dwellWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.probe(.hover) }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: work)
    }

    // MARK: - Probing

    /// Pointer in AX coordinates (top-left origin of the primary screen).
    private func pointerAX() -> CGPoint {
        let m = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: m.x, y: primaryHeight - m.y)
    }

    /// Mouse-up reads are tried at these delays (seconds after release) until one finds text.
    private let mouseUpDelays: [TimeInterval] = [0.08, 0.3, 0.8]
    private var mouseUpGeneration = 0

    private func probe(_ trigger: Trigger, at fixedPoint: CGPoint? = nil, attempt: Int = 0) {
        guard AXIsProcessTrusted() else { updateStatusTitle(); return }
        let point = fixedPoint ?? pointerAX()

        if trigger == .hover {
            guard hypot(point.x - lastProbePoint.x, point.y - lastProbePoint.y) > 2 else { return }
        }
        lastProbePoint = point

        var result = reader.read(at: point, restoreTables: trigger != .hover)
        result.trigger = trigger
        result.attempt = attempt

        switch trigger {
        case .hover:
            guard result.found, result.pointerInside == true else { return }
            log(result)
            let key = "\(result.pid):\(result.text!.hashValue)"
            if key != lastHoverKey { stats.record(result) } // count each selection once
            lastHoverKey = key
            panel.show(result)

        case .mouseUp:
            if attempt == 0 { mouseUpGeneration += 1 }
            let generation = mouseUpGeneration
            log(result)
            if !result.found, !result.secure, attempt + 1 < mouseUpDelays.count {
                let wait = mouseUpDelays[attempt + 1] - mouseUpDelays[attempt]
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    // Skip if a newer selection started meanwhile.
                    guard let self, generation == self.mouseUpGeneration else { return }
                    self.probe(.mouseUp, at: point, attempt: attempt + 1)
                }
                return
            }
            if !result.found, !result.secure {
                // Apps like Zed draw their own text and share nothing through Accessibility.
                result.note = "\(result.appName) shares no selection via Accessibility. Press ⌥⌘R to copy it instead."
            }
            lastHoverKey = nil
            stats.record(result)
            panel.show(result)

        case .hotkey:
            log(result)
            if result.found || result.secure {
                stats.record(result)
                panel.show(result)
                return
            }
            let app = NSWorkspace.shared.frontmostApplication
            let appName = app?.localizedName ?? result.appName
            stats.recordClipboardTry(app: appName)
            Task { @MainActor in
                let start = CFAbsoluteTimeGetCurrent()
                let text = await self.clipboard.read()
                var r = result
                r.appName = appName
                r.bundleID = app?.bundleIdentifier ?? r.bundleID
                r.elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
                if let text, !text.isEmpty {
                    r.method = .clipboard
                    r.text = text
                    r.note = nil
                } else {
                    r.note = "AX and ⌘C both found nothing"
                }
                r.diagnostics = ["⌘C fallback: \(text == nil ? "clipboard did not change" : "clipboard changed but had no plain text") "
                                 + String(format: "after %.0f ms", r.elapsedMs)]
                if r.found { r.diagnostics = [String(format: "⌘C fallback: got %d chars in %.0f ms", r.text!.count, r.elapsedMs)] }
                self.log(r)
                self.stats.record(r)
                self.panel.show(r)
            }
        }
    }

    // MARK: - Diagnostics (no selected text, only roles, error codes and counts)

    private var diagnosticLog: [String] = []
    private var logCounter = 0

    private func log(_ r: ProbeResult) {
        logCounter += 1
        let head = String(format: "#%d %@%@ · %@ · %@ · %@ · position %@ · %.0f ms",
                          logCounter, r.trigger.rawValue,
                          r.attempt > 0 ? " (retry \(r.attempt))" : "",
                          r.bundleID, r.method.rawValue,
                          r.found ? "\(r.text!.count) chars" : (r.note ?? "nothing"),
                          r.bounds == nil ? "missing" : "ok", r.elapsedMs)
        diagnosticLog.append(([head] + r.diagnostics.map { "    " + $0 }).joined(separator: "\n"))
        if diagnosticLog.count > 40 { diagnosticLog.removeFirst(diagnosticLog.count - 40) }
    }

    @objc private func copyDiagnostics() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("SelectionProbe diagnostics (last \(diagnosticLog.count) reads)\n\n" + diagnosticLog.joined(separator: "\n\n"),
                     forType: .string)
    }

    // MARK: - Chromium / Electron

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        prepare(app)
    }

    private func prepare(_ app: NSRunningApplication) {
        guard webAccessibilityEnabled, AXIsProcessTrusted() else { return }
        reader.enableWebAccessibility(for: app)
    }

    // MARK: - Menu

    private func updateStatusTitle() {
        statusItem.button?.title = AXIsProcessTrusted() ? "HR" : "HR ⚠︎"
        statusItem.button?.toolTip = "SelectionProbe"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let trusted = AXIsProcessTrusted()

        let header = NSMenuItem(title: trusted ? "Accessibility: granted" : "Accessibility: NOT granted", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if !trusted {
            menu.addItem(item("Grant Accessibility…", #selector(openAccessibilitySettings)))
        }
        menu.addItem(.separator())

        menu.addItem(toggle("Probe on hover (350 ms rest)", hoverEnabled, #selector(toggleHover)))
        menu.addItem(toggle("Probe after highlighting (mouse-up)", mouseUpEnabled, #selector(toggleMouseUp)))
        menu.addItem(toggle("Turn on accessibility in Chrome/Electron apps", webAccessibilityEnabled, #selector(toggleWeb)))
        let hk = NSMenuItem(title: "Probe selection now (⌥⌘R, falls back to ⌘C)", action: #selector(probeNow), keyEquivalent: "")
        hk.target = self
        menu.addItem(hk)
        menu.addItem(.separator())

        let results = NSMenuItem(title: "Results by app", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let lines = stats.summaryLines()
        if lines.isEmpty {
            let empty = NSMenuItem(title: "No reads yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        }
        for line in lines {
            let i = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            i.isEnabled = false
            sub.addItem(i)
        }
        results.submenu = sub
        menu.addItem(results)
        menu.addItem(item("Copy report as Markdown", #selector(copyReport)))
        menu.addItem(item("Copy diagnostics (last 40 reads)", #selector(copyDiagnostics)))
        menu.addItem(item("Reset results", #selector(resetStats)))
        menu.addItem(.separator())
        menu.addItem(item("Quit SelectionProbe", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let i = item(title, action)
        i.state = on ? .on : .off
        return i
    }

    @objc private func toggleHover() { hoverEnabled.toggle(); if !hoverEnabled { panel.hide() } }
    @objc private func toggleMouseUp() { mouseUpEnabled.toggle() }
    @objc private func toggleWeb() {
        webAccessibilityEnabled.toggle()
        if let front = NSWorkspace.shared.frontmostApplication { prepare(front) }
    }
    // From the menu, the pointer is on the menu bar, so this reads the focused element / ⌘C.
    @objc private func probeNow() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.probe(.hotkey) } }

    @objc private func copyReport() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(stats.markdown(), forType: .string)
    }

    @objc private func resetStats() { stats.reset(); diagnosticLog = []; logCounter = 0 }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
