import AppKit
import ApplicationServices
import Combine
import HoverReadCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let monitor = SelectionMonitor()
    private var speech: SpeechController!
    private var bar: ActionBar!
    private var cancellables = Set<AnyCancellable>()
    private var trustTimer: Timer?
    private var lastSelection: CapturedSelection?

    private let defaults = UserDefaults.standard
    private var hoverEnabled: Bool {
        get { defaults.object(forKey: "hoverEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hoverEnabled"); monitor.hoverEnabled = newValue }
    }
    private var selectAllEnabled: Bool {
        get { defaults.object(forKey: "selectAllEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "selectAllEnabled"); monitor.selectAllEnabled = newValue }
    }
    private var filterMode: FilterMode {
        get { FilterMode(rawValue: defaults.string(forKey: "filterMode") ?? "") ?? .smart }
        set { defaults.set(newValue.rawValue, forKey: "filterMode"); bar.model.filter = newValue }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        speech = SpeechController()
        bar = ActionBar(speech: speech)
        bar.model.filter = filterMode

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        speech.$isSpeaking.sink { [weak self] _ in DispatchQueue.main.async { self?.updateIcon() } }
            .store(in: &cancellables)

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    if AXIsProcessTrusted() { t.invalidate(); self?.updateIcon() }
                }
            }
        }

        monitor.hoverEnabled = hoverEnabled
        monitor.selectAllEnabled = selectAllEnabled
        monitor.onSelection = { [weak self] sel, trigger in
            MainActor.assumeIsolated { self?.handle(sel, trigger) }
        }
        monitor.onPointerDown = { [weak self] in
            MainActor.assumeIsolated { self?.bar.hide() }
        }
        monitor.onEscape = { [weak self] in
            MainActor.assumeIsolated {
                self?.speech.stop()
                self?.bar.hide()
            }
        }
        monitor.start()
    }

    private func handle(_ sel: CapturedSelection, _ trigger: SelectionMonitor.Trigger) {
        lastSelection = sel
        // Resting on the same highlight shouldn't re-open the bar over and over.
        if trigger == .hover, bar.isVisible, bar.currentText == sel.text { return }
        bar.show(sel)
    }

    // MARK: - Menu bar

    private func updateIcon() {
        let symbol: String
        if !AXIsProcessTrusted() { symbol = "exclamationmark.triangle" }
        else if speech?.isSpeaking == true { symbol = "waveform" }
        else { symbol = "text.bubble" }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "HoverRead")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "HoverRead"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !AXIsProcessTrusted() {
            menu.addItem(item("Grant Accessibility permission…", #selector(openAccessibilitySettings)))
            menu.addItem(.separator())
        }

        if speech.isSpeaking {
            menu.addItem(item("Stop speaking", #selector(stopSpeaking), key: "."))
        } else {
            let speakItem = item("Speak last selection", #selector(speakLast))
            speakItem.isEnabled = lastSelection != nil
            menu.addItem(speakItem)
        }
        menu.addItem(item("Read selection now (⌥⌘R)", #selector(readNow)))
        menu.addItem(.separator())

        let hover = item("Show actions on hover", #selector(toggleHover))
        hover.state = hoverEnabled ? .on : .off
        menu.addItem(hover)
        let selectAll = item("Show actions after Select All (⌘A / ⌃A)", #selector(toggleSelectAll))
        selectAll.state = selectAllEnabled ? .on : .off
        menu.addItem(selectAll)

        let filterItem = NSMenuItem(title: "Speech filter", action: nil, keyEquivalent: "")
        let filterMenu = NSMenu()
        for (mode, title) in [(FilterMode.smart, "Smart: words, numbers and pauses"),
                              (.strict, "Strict: letters and digits only"),
                              (.off, "Off: read text as selected")] {
            let i = item(title, #selector(chooseFilter(_:)))
            i.representedObject = mode.rawValue
            i.state = filterMode == mode ? .on : .off
            filterMenu.addItem(i)
        }
        filterItem.submenu = filterMenu
        menu.addItem(filterItem)

        menu.addItem(.separator())
        let engine = NSMenuItem(title: "Voice: \(speech.engineDescription)", action: nil, keyEquivalent: "")
        engine.isEnabled = false
        menu.addItem(engine)
        menu.addItem(.separator())
        menu.addItem(item("Quit HoverRead", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func speakLast() {
        guard let sel = lastSelection else { return }
        speech.speak(sel.text, filter: filterMode)
    }

    @objc private func stopSpeaking() { speech.stop() }

    // From the menu the pointer is on the menu bar, so this reads the focused element or uses ⌘C.
    @objc private func readNow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.readNow() }
    }

    @objc private func toggleHover() {
        hoverEnabled.toggle()
        if !hoverEnabled { bar.hide() }
    }

    @objc private func toggleSelectAll() { selectAllEnabled.toggle() }

    @objc private func chooseFilter(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = FilterMode(rawValue: raw) { filterMode = mode }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
