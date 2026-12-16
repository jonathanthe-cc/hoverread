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
    private var marker: ReadingMarker!
    private var review: ReviewCenter!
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
    private var articleOnSelectAll: Bool {
        get { defaults.object(forKey: "articleOnSelectAll") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "articleOnSelectAll"); monitor.articleOnSelectAll = newValue }
    }
    private var showMarker: Bool {
        get { defaults.object(forKey: "showMarker") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showMarker"); marker.isEnabled = newValue }
    }
    private var markerFollows: Bool {
        get { defaults.object(forKey: "markerFollows") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "markerFollows"); marker.follows = newValue }
    }
    private var filterMode: FilterMode {
        get { FilterMode(rawValue: defaults.string(forKey: "filterMode") ?? "") ?? .smart }
        set { defaults.set(newValue.rawValue, forKey: "filterMode"); bar.model.filter = newValue }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        speech = SpeechController(voices: VoiceSettings())
        bar = ActionBar(speech: speech)
        marker = ReadingMarker(speech: speech)
        marker.isEnabled = showMarker
        marker.follows = markerFollows
        bar.model.filter = filterMode
        review = ReviewCenter(speech: speech)
        bar.onSaveForReview = { [weak self] sel in
            guard let self else { return "" }
            switch self.review.add(sel, automatic: false) {
            case .added: return "Saved for review"
            case .alreadySaved: return "Already in reviews"
            case .tooShort: return "Too short for cards"
            }
        }
        bar.onSpeak = { [weak self] sel in self?.review.listening(to: sel) }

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
        monitor.articleOnSelectAll = articleOnSelectAll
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
        if !AXIsProcessTrusted() {
            let warning = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "HoverRead needs Accessibility permission")
            warning?.isTemplate = true
            statusItem.button?.image = warning
            statusItem.button?.toolTip = "HoverRead needs Accessibility permission"
            return
        }
        statusItem.button?.image = MenuBarIcon.image(speaking: speech?.isSpeaking == true)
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
        menu.addItem(item("Read page or section under pointer (⌃⌥A)", #selector(readPage)))
        menu.addItem(item("Read article in front window (⌃⌥W)", #selector(readArticle)))
        menu.addItem(.separator())
        let dueCount = review.due.count
        let reviewItem = item(dueCount > 0 ? "Review lessons… (\(dueCount) due)" : "Review lessons…", #selector(openReview))
        reviewItem.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
        menu.addItem(reviewItem)
        addReviewMenu(to: menu)
        menu.addItem(.separator())

        let hover = item("Show actions on hover", #selector(toggleHover))
        hover.state = hoverEnabled ? .on : .off
        menu.addItem(hover)
        let selectAll = item("Show actions after Select All (⌘A / ⌃A)", #selector(toggleSelectAll))
        selectAll.state = selectAllEnabled ? .on : .off
        menu.addItem(selectAll)
        let article = item("On web pages, Select All reads only the article", #selector(toggleArticleOnSelectAll))
        article.state = articleOnSelectAll ? .on : .off
        article.indentationLevel = 1
        menu.addItem(article)
        let markerItem = item("Highlight what's being read", #selector(toggleMarker))
        markerItem.state = showMarker ? .on : .off
        menu.addItem(markerItem)
        let follow = item("Scroll web pages to follow along", #selector(toggleFollow))
        follow.state = markerFollows ? .on : .off
        follow.indentationLevel = 1
        follow.isEnabled = showMarker
        menu.addItem(follow)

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
        addVoiceMenus(to: menu)
        menu.addItem(.separator())
        let engine = NSMenuItem(title: "Engine: \(speech.engineDescription)", action: nil, keyEquivalent: "")
        engine.isEnabled = false
        menu.addItem(engine)
        menu.addItem(.separator())
        menu.addItem(item("Quit HoverRead", #selector(quit), key: "q"))
    }

    // MARK: - Review

    private func addReviewMenu(to menu: NSMenu) {
        let settings = NSMenuItem(title: "Review settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let auto = item("Make lessons from articles I listen to", #selector(toggleAutoReview))
        auto.state = review.autoCapture ? .on : .off
        sub.addItem(auto)
        let remind = item("Remind me when reviews are due", #selector(toggleReminders))
        remind.state = review.remindersOn ? .on : .off
        sub.addItem(remind)
        sub.addItem(.separator())
        sub.addItem(NSMenuItem.sectionHeader(title: "Cards written by"))
        for (writer, title) in [(ReviewCenter.CardWriter.onDevice, "This Mac (private)"),
                                (.gemini, "Gemini (sends the page text to Google)")] {
            let i = item(title, #selector(chooseCardWriter(_:)))
            i.representedObject = writer.rawValue
            i.state = review.cardWriter == writer ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(item("Play the reminder sound", #selector(playChime)))
        sub.addItem(item("Show the reminder now", #selector(showReminder)))
        settings.submenu = sub
        menu.addItem(settings)
    }

    @objc private func openReview() { review.openWindow(start: false) }
    @objc private func toggleAutoReview() { review.autoCapture.toggle() }
    @objc private func toggleReminders() { review.remindersOn.toggle() }
    @objc private func playChime() { review.playChime() }
    @objc private func showReminder() { review.checkReminder(force: true) }
    @objc private func chooseCardWriter(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let writer = ReviewCenter.CardWriter(rawValue: raw) else { return }
        review.chooseCardWriter(writer)
    }

    // MARK: - Voices, delivery, speed

    private func addVoiceMenus(to menu: NSMenu) {
        let settings = speech.voices
        let voicesItem = NSMenuItem(title: "Voices", action: nil, keyEquivalent: "")
        let voicesMenu = NSMenu()
        if settings.catalog.isEmpty {
            let note = NSMenuItem(title: "Only the built-in voice: run scripts/fetch-voices.sh", action: nil, keyEquivalent: "")
            note.isEnabled = false
            voicesMenu.addItem(note)
        }
        let hint = NSMenuItem(title: "Choosing a voice plays a sample", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        voicesMenu.addItem(hint)
        voicesMenu.addItem(.separator())
        for lang in ["en", "fr", "de", "es", "pt"] {
            let current = settings.voice(for: lang)
            let langItem = NSMenuItem(title: "\(VoiceSettings.languageNames[lang] ?? lang): \(current.name)", action: nil, keyEquivalent: "")
            let langMenu = NSMenu()
            var lastGender: String?
            for v in settings.voices(for: lang) {
                if v.gender != lastGender {
                    if lastGender != nil { langMenu.addItem(.separator()) }
                    langMenu.addItem(NSMenuItem.sectionHeader(title: v.gender.isEmpty ? "Model" : v.gender.capitalized))
                    lastGender = v.gender
                }
                let i = item(v.detail.isEmpty ? v.name : "\(v.name)  ·  \(v.detail)", #selector(chooseVoice(_:)))
                i.representedObject = v
                i.toolTip = v.description
                i.state = v.id == current.id ? .on : .off
                langMenu.addItem(i)
            }
            langItem.submenu = langMenu
            voicesMenu.addItem(langItem)
        }
        voicesItem.submenu = voicesMenu
        menu.addItem(voicesItem)

        let deliveryItem = NSMenuItem(title: "Delivery", action: nil, keyEquivalent: "")
        let deliveryMenu = NSMenu()
        for d in Delivery.allCases {
            let i = item(d.title, #selector(chooseDelivery(_:)))
            i.representedObject = d.rawValue
            i.state = settings.delivery == d ? .on : .off
            deliveryMenu.addItem(i)
        }
        deliveryItem.submenu = deliveryMenu
        menu.addItem(deliveryItem)

        let paceItem = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
        let paceMenu = NSMenu()
        for p in Pace.allCases {
            let i = item(p.title, #selector(choosePace(_:)))
            i.representedObject = p.rawValue
            i.state = settings.pace == p ? .on : .off
            paceMenu.addItem(i)
        }
        paceItem.submenu = paceMenu
        menu.addItem(paceItem)

        let tablesItem = NSMenuItem(title: "Tables", action: nil, keyEquivalent: "")
        let tablesMenu = NSMenu()
        for t in TableStyle.allCases {
            let i = item(t.title, #selector(chooseTableStyle(_:)))
            i.representedObject = t.rawValue
            i.state = settings.tableStyle == t ? .on : .off
            tablesMenu.addItem(i)
        }
        tablesItem.submenu = tablesMenu
        menu.addItem(tablesItem)

        let pausesItem = NSMenuItem(title: "Pauses", action: nil, keyEquivalent: "")
        let pausesMenu = NSMenu()
        for p in PauseLength.allCases {
            let i = item(p.title, #selector(choosePauseLength(_:)))
            i.representedObject = p.rawValue
            i.state = settings.pauseLength == p ? .on : .off
            pausesMenu.addItem(i)
        }
        pausesItem.submenu = pausesMenu
        menu.addItem(pausesItem)
    }

    @objc private func chooseTableStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let t = TableStyle(rawValue: raw) else { return }
        speech.voices.tableStyle = t
        bar.model.tableStyle = t
    }

    @objc private func choosePauseLength(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = PauseLength(rawValue: raw) else { return }
        speech.voices.pauseLength = p
    }

    @objc private func chooseVoice(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Voice else { return }
        speech.voices.select(v)
        speech.preview(v)
    }

    @objc private func chooseDelivery(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let d = Delivery(rawValue: raw) else { return }
        speech.voices.delivery = d
        speech.preview(speech.voices.voice(for: "en"))
    }

    @objc private func choosePace(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = Pace(rawValue: raw) else { return }
        speech.voices.pace = p
        speech.preview(speech.voices.voice(for: "en"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func speakLast() {
        guard let sel = lastSelection else { return }
        speech.speak(sel.text, filter: filterMode, locator: sel.locator)
    }

    @objc private func stopSpeaking() { speech.stop() }

    // From the menu the pointer is on the menu bar, so this reads the focused element or uses ⌘C.
    @objc private func readNow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.readNow() }
    }

    // From the menu the pointer is on the menu bar, so this reads the most visible page of the front window.
    @objc private func readPage() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.readPage() }
    }

    @objc private func toggleHover() {
        hoverEnabled.toggle()
        if !hoverEnabled { bar.hide() }
    }

    @objc private func toggleSelectAll() { selectAllEnabled.toggle() }
    @objc private func toggleArticleOnSelectAll() { articleOnSelectAll.toggle() }
    @objc private func toggleMarker() { showMarker.toggle() }
    @objc private func toggleFollow() { markerFollows.toggle() }

    @objc private func readArticle() {
        // After the menu closes, so the front window is the reader's page again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.readArticle() }
    }

    @objc private func chooseFilter(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = FilterMode(rawValue: raw) { filterMode = mode }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
