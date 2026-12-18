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
    private var transcript: TranscriptPlayer!
    /// What is being read (or was read last): for saving and copying from the mini player.
    private var reading: CapturedSelection?
    private var skimTask: Task<Void, Never>?
    private var skimID = 0
    private let autoSkim = AutoSkimWatcher()
    /// The site of the last automatic skim, for "Don't auto-skim <site>".
    private var lastAutoSkimHost: String?
    private var review: ReviewCenter!
    private var practice: PracticeCenter!
    private var notes: NotesCenter!
    private var ask: AskPanel!
    private var cancellables = Set<AnyCancellable>()
    private var trustTimer: Timer?
    private var lastSelection: CapturedSelection?
    private var obsidian: ObsidianSync!
    private var api: LocalAPI!
    private var exportTask: Task<Void, Never>?
    private var exportProgress: Double?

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
    private var skimEngine: SkimEngine {
        get { SkimEngine(rawValue: defaults.string(forKey: "skimEngine") ?? "") ?? SkimEngine.defaultEngine }
        set { defaults.set(newValue.rawValue, forKey: "skimEngine") }
    }
    private var skimLength: Skim.Length {
        get { Skim.Length(rawValue: defaults.string(forKey: "skimLength") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "skimLength") }
    }
    private var skimReadsAloud: Bool {
        get { defaults.object(forKey: "skimReadsAloud") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "skimReadsAloud") }
    }
    /// Skim blog posts as soon as they open. Off until turned on: it sends pages to Google without a key press.
    private var autoSkimEnabled: Bool {
        get { defaults.bool(forKey: "autoSkim") }
        set { defaults.set(newValue, forKey: "autoSkim"); newValue ? autoSkim.start() : autoSkim.stop() }
    }
    private var autoSkimBlocked: [String] {
        get { defaults.stringArray(forKey: "autoSkimBlocked") ?? [] }
        set { defaults.set(newValue, forKey: "autoSkimBlocked") }
    }
    /// Automatic skims a day that may use Gemini; after that they use Apple Intelligence or HoverRead's own
    /// picker, so browsing doesn't use up the free tier that Ask Gemini and Practice need too.
    private static let autoSkimGeminiPerDay = 10
    private var autoSkimGeminiToday: Int {
        get { defaults.string(forKey: "autoSkimDay") == Self.today() ? defaults.integer(forKey: "autoSkimGeminiCount") : 0 }
        set { defaults.set(Self.today(), forKey: "autoSkimDay"); defaults.set(newValue, forKey: "autoSkimGeminiCount") }
    }
    private static func today() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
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
        practice = PracticeCenter()
        practice.onReflection = { [weak self] r in
            let f = DateFormatter()
            f.dateFormat = "EEE d MMM, HH:mm"
            self?.notes.add(text: r.noteText, title: "Practice reflection, \(f.string(from: r.date))", tags: ["reflection"])
        }
        bar.onPractice = { [weak self] sel in self?.startPractice(text: sel.text, title: sel.pageTitle ?? sel.windowTitle, url: sel.url) ?? "" }
        bar.onSpeak = { [weak self] sel in
            self?.reading = sel
            self?.review.listening(to: sel)
        }
        bar.onSkim = { [weak self] sel in self?.skim(sel) }
        setUpNotesAndGemini()
        transcript = TranscriptPlayer(speech: speech)
        transcript.onSave = { [weak self] in self?.saveReadingForReview() ?? "" }
        transcript.onCopy = { [weak self] in self?.copyReadingAsNote() ?? "" }
        transcript.summaryForReading = { [weak self] in self?.reading?.skim?.summary }
        transcript.bookForReading = { [weak self] in self?.currentReading?.book }
        transcript.onReadUnit = { [weak self] pos in self?.readBookUnit(pos) }
        obsidian = ObsidianSync(review: review)
        review.onChange = { [weak self] in self?.obsidian.scheduleSync() }
        api = LocalAPI { [weak self] request in await self?.handleAPI(request) ?? (500, ["error": "Not ready"]) }
        if api.enabled { api.start() }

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
                self?.skimTask?.cancel()
                self?.marker.clearSkim()
            }
        }
        monitor.onSkim = { [weak self] sel in
            MainActor.assumeIsolated { self?.skim(sel) }
        }
        monitor.onClipboard = { [weak self] in
            MainActor.assumeIsolated { self?.readClipboard() }
        }
        monitor.onSkip = { [weak self] n in
            MainActor.assumeIsolated { self?.speech.skip(sections: n) }
        }
        monitor.start()

        autoSkim.readFrontArticle = { [weak self] done in
            guard let self else { return done(nil) }
            self.monitor.frontArticle(done)
        }
        autoSkim.canStart = { [weak self] in
            guard let self else { return false }
            return !self.speech.isSpeaking && self.skimTask == nil
        }
        autoSkim.isBlocked = { [weak self] host in
            self?.autoSkimBlocked.contains { host == $0 || host.hasSuffix("." + $0) } ?? false
        }
        autoSkim.onBlogPost = { [weak self] sel, _ in self?.skim(sel, automatic: true) }
        if autoSkimEnabled { autoSkim.start() }
    }

    private func handle(_ sel: CapturedSelection, _ trigger: SelectionMonitor.Trigger) {
        lastSelection = sel
        // Resting on the same highlight shouldn't re-open the bar over and over.
        if trigger == .hover, bar.isVisible, bar.currentText == sel.text { return }
        bar.show(sel)
    }

    // MARK: - Menu bar

    private func updateIcon() {
        statusItem.button?.title = exportProgress.map { " \(Int($0 * 100))%" } ?? ""
        statusItem.button?.imagePosition = .imageLeading
        if !AXIsProcessTrusted() {
            let warning = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "HoverRead needs Accessibility permission")
            warning?.isTemplate = true
            statusItem.button?.image = warning
            statusItem.button?.toolTip = "HoverRead: clipboard mode. Copy text and press ⌥⌘R. Grant Accessibility to read highlights directly."
            return
        }
        statusItem.button?.image = MenuBarIcon.image(speaking: speech?.isSpeaking == true)
        statusItem.button?.toolTip = "HoverRead"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !AXIsProcessTrusted() {
            let note = NSMenuItem(title: "Clipboard mode: copy text, then press ⌥⌘R", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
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
        menu.addItem(item("Read PDF chapter under pointer (⌃⌥C)", #selector(readChapter)))
        menu.addItem(item("Read article in front window (⌃⌥W)", #selector(readArticle)))
        menu.addItem(item("Read clipboard", #selector(readClipboardItem)))
        menu.addItem(item("Skim the page in front window (⌃⌥S)", #selector(skimFront)))
        addSkimMenu(to: menu)
        if exportTask != nil {
            menu.addItem(item("Stop saving audio (\(Int((exportProgress ?? 0) * 100))%)", #selector(cancelExport)))
        } else {
            let save = item("Save last reading as audio…", #selector(saveAudio))
            save.isEnabled = lastSelection != nil && speech.usesPhonon
            menu.addItem(save)
        }
        menu.addItem(.separator())
        addNotesMenu(to: menu)
        menu.addItem(.separator())
        let dueCount = review.due.count
        let reviewItem = item(dueCount > 0 ? "Review lessons… (\(dueCount) due)" : "Review lessons…", #selector(openReview))
        reviewItem.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
        menu.addItem(reviewItem)
        let practiceDue = practice.dueCount
        let practiceItem = item(practiceDue > 0 ? "Practice… (\(practiceDue) due)" : "Practice…", #selector(openPractice))
        practiceItem.image = NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)
        menu.addItem(practiceItem)
        menu.addItem(item("Make a lesson from a link…", #selector(lessonFromLink)))
        addReviewMenu(to: menu)
        addObsidianMenu(to: menu)
        addAPIMenu(to: menu)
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
        if marker.hasSkim {
            let clear = item("Clear skim highlights (Esc)", #selector(clearSkim))
            clear.indentationLevel = 1
            menu.addItem(clear)
        }
        if autoSkimEnabled, let host = lastAutoSkimHost {
            let block = item("Don't auto-skim \(host)", #selector(blockAutoSkimHost))
            block.indentationLevel = 1
            menu.addItem(block)
        }
        let player = item("Show transcript in a mini player", #selector(toggleTranscript))
        player.state = transcript.isEnabled ? .on : .off
        player.toolTip = "A floating window with the text being read in large type. It stays put when you switch tabs or apps."
        menu.addItem(player)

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

    // MARK: - Smart skim

    private func addSkimMenu(to menu: NSMenu) {
        let top = NSMenuItem(title: "Smart skim", action: nil, keyEquivalent: "")
        top.indentationLevel = 1
        let sub = NSMenu()
        sub.addItem(NSMenuItem.sectionHeader(title: "Passages picked by"))
        let apple = AppleCardWriter.status
        for engine in SkimEngine.allCases {
            let i = item(engine.title, #selector(chooseSkimEngine(_:)))
            i.representedObject = engine.rawValue
            i.state = skimEngine == engine ? .on : .off
            if engine == .apple, case .unavailable(let why) = apple { i.isEnabled = false; i.toolTip = why }
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(NSMenuItem.sectionHeader(title: "Length"))
        for length in Skim.Length.allCases {
            let i = item(length.title, #selector(chooseSkimLength(_:)))
            i.representedObject = length.rawValue
            i.state = skimLength == length ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        let auto = item("Skim blog posts automatically", #selector(toggleAutoSkim))
        auto.state = autoSkimEnabled ? .on : .off
        auto.toolTip = "When a blog post opens in your browser, mark the passages worth reading in green, without a key press. "
            + "Pages are sent to the model chosen above."
        sub.addItem(auto)
        if !autoSkimBlocked.isEmpty {
            let unblock = item("Auto-skim on every site again (\(autoSkimBlocked.count) off)", #selector(unblockAutoSkim))
            unblock.indentationLevel = 1
            unblock.toolTip = autoSkimBlocked.joined(separator: ", ")
            sub.addItem(unblock)
        }
        let aloud = item("Read the passages aloud when ready", #selector(toggleSkimAloud))
        aloud.state = skimReadsAloud ? .on : .off
        sub.addItem(aloud)
        top.submenu = sub
        menu.addItem(top)
    }

    @objc private func skimFront() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.skimPage() }
    }
    @objc private func clearSkim() { marker.clearSkim() }
    @objc private func toggleSkimAloud() { skimReadsAloud.toggle() }
    @objc private func blockAutoSkimHost() {
        guard let host = lastAutoSkimHost else { return }
        autoSkimBlocked.append(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        lastAutoSkimHost = nil
        marker.clearSkim()
    }
    @objc private func unblockAutoSkim() { autoSkimBlocked = [] }
    @objc private func toggleAutoSkim() {
        if autoSkimEnabled { autoSkimEnabled = false; return }
        if skimEngine == .gemini || skimEngine == .auto {
            let alert = NSAlert()
            alert.messageText = "Skim blog posts automatically?"
            alert.informativeText = """
                When a page in your browser looks like a blog post, HoverRead skims it on its own and marks the \
                passages worth reading in green. Its text is sent to \(skimEngine == .gemini ? "Google (Gemini)" : "the model chosen under Smart skim") \
                each time, without you pressing a key. Search, mail, social, shopping and docs sites are never skimmed.

                At most \(Self.autoSkimGeminiPerDay) automatic skims a day use Gemini; after that they're picked on your Mac.
                """
            alert.addButton(withTitle: "Turn On")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        autoSkimEnabled = true
    }
    @objc private func chooseSkimEngine(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let e = SkimEngine(rawValue: raw) { skimEngine = e }
    }
    @objc private func chooseSkimLength(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let l = Skim.Length(rawValue: raw) { skimLength = l }
    }

    /// Asks the chosen model which passages of `sel` are worth reading, marks them on the page,
    /// and reads just those (they can then be saved for review or copied as a note).
    /// `automatic`: a blog post that just opened (`AutoSkimWatcher`). It isn't read aloud, and after
    /// `autoSkimGeminiPerDay` of them a day Gemini is left for what you ask for yourself.
    private func skim(_ sel: CapturedSelection, automatic: Bool = false) {
        guard sel.skim == nil else { return }
        lastSelection = sel
        skimTask?.cancel()
        speech.stop()
        marker.clearSkim()
        var engine = skimEngine
        if automatic, engine == .gemini, autoSkimGeminiToday >= Self.autoSkimGeminiPerDay { engine = .auto }
        let length = skimLength
        let resolved = engine == .auto && !AppleCardWriter.isAvailable ? SkimEngine.onDevice : engine
        if automatic { lastAutoSkimHost = sel.url.flatMap { URL(string: $0)?.host?.lowercased() } }
        bar.show(sel)
        bar.setStatus("\(automatic ? "Blog post. " : "")Skimming with \(resolved.shortName)…", busy: true)
        let title = sel.pageTitle ?? sel.windowTitle
        skimID += 1
        let id = skimID
        skimTask = Task { [weak self] in
            defer { if self?.skimID == id { self?.skimTask = nil } }
            do {
                let outcome = try await SkimWriter.skim(title: title, text: sel.text, length: length, engine: engine)
                guard let self, !Task.isCancelled else { return }
                if automatic, outcome.engine == .gemini { self.autoSkimGeminiToday += 1 }
                self.showSkim(outcome, of: sel, automatic: automatic)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.bar.setStatus(error.localizedDescription)
            }
        }
    }

    private func showSkim(_ outcome: SkimWriter.Outcome, of sel: CapturedSelection, automatic: Bool = false) {
        let result = outcome.result
        guard !result.passages.isEmpty else { bar.setStatus("Nothing stood out to skim. Read it all instead."); return }
        var skimmed = sel
        skimmed.text = result.text
        skimmed.skim = result
        skimmed.label = result.label
        skimmed.section = sel.section.map { "\($0) (skim)" } ?? "Skim"
        skimmed.detail = [result.summary, outcome.note].compactMap { $0 }.joined(separator: "\n")
        lastSelection = skimmed
        if showMarker, let locator = sel.locator { marker.showSkim(result.passages.map(\.text), locator: locator) }
        bar.show(skimmed)
        bar.setStatus(outcome.note ?? result.summary.map { "In short: \($0)" }
                      ?? "Picked by \(outcome.engine.shortName). Marked in green on the page.")
        if skimReadsAloud, !automatic { bar.speak() }
    }

    // MARK: - Notes and Ask Gemini

    private func setUpNotesAndGemini() {
        notes = NotesCenter()
        ask = AskPanel(speech: speech)
        ask.speakFilter = { [weak self] in self?.filterMode ?? .smart }
        ask.onSave = { [weak self] model in self?.saveConversation(model) ?? "" }
        notes.onSpeak = { [weak self] note in
            guard let self else { return }
            self.speech.speak(note.raw, filter: self.filterMode, title: note.title)
        }
        notes.onAsk = { [weak self] note in
            self?.ask.show(passage: note.raw, source: note.sourceLine.isEmpty ? nil : note.sourceLine,
                           selection: nil, noteID: note.id, history: note.exchanges)
        }
        bar.onAddNote = { [weak self] sel in self?.addNote(sel) ?? "" }
        bar.onAsk = { [weak self] sel in self?.askGemini(sel) }
    }

    private func addNote(_ sel: CapturedSelection) -> String {
        guard let saved = notes.add(sel) else { return "Nothing to save" }
        return saved.isNew ? "Added to Notes" : "Already in Notes"
    }

    private func askGemini(_ sel: CapturedSelection) {
        lastSelection = sel
        let source = [sel.appName, sel.pageTitle ?? sel.windowTitle].compactMap { $0 }.joined(separator: " · ")
        ask.show(passage: sel.text, source: source, selection: sel, noteID: nil)
    }

    /// Saves Ask Gemini's new questions and answers: into the note they came from, or as a new note.
    private func saveConversation(_ model: AskModel) -> String {
        let fresh = Array(model.exchanges.dropFirst(model.savedCount))
        if let id = model.noteID {
            guard !fresh.isEmpty else { return "Already saved" }
            notes.append(fresh, to: id)
        } else {
            let sel = model.selection ?? CapturedSelection(text: model.passage, bounds: nil, appName: model.source ?? "HoverRead",
                                                           bundleID: nil, pid: 0, windowTitle: nil, source: .clipboard)
            guard let saved = notes.add(sel, exchanges: fresh) else { return "Nothing to save" }
            model.noteID = saved.note.id
        }
        model.savedCount = model.exchanges.count
        return "Saved to Notes"
    }

    private func addNotesMenu(to menu: NSMenu) {
        let add = item("Add last selection to Notes", #selector(addLastToNotes))
        add.isEnabled = lastSelection != nil
        menu.addItem(add)
        let askItem = item("Ask Gemini about last selection…", #selector(askAboutLast))
        askItem.isEnabled = lastSelection != nil
        menu.addItem(askItem)
        let open = item(notes.total > 0 ? "Open Notes… (\(notes.total))" : "Open Notes…", #selector(openNotes))
        open.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)
        menu.addItem(open)

        let top = NSMenuItem(title: "Ask Gemini settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let keyState: String
        if GeminiClient.keyFromEnvironment { keyState = "API key: from GEMINI_API_KEY variable" }
        else if GeminiClient.apiKey() != nil { keyState = "API key: in Keychain" }
        else { keyState = "API key: not set" }
        let state = NSMenuItem(title: keyState, action: nil, keyEquivalent: "")
        state.isEnabled = false
        sub.addItem(state)
        sub.addItem(item("API key…", #selector(editGeminiKey)))
        sub.addItem(item("Model: \(GeminiClient.model)…", #selector(editGeminiModel)))
        top.submenu = sub
        menu.addItem(top)
    }

    @objc private func addLastToNotes() {
        guard let sel = lastSelection else { return }
        let message = addNote(sel)
        if bar.isVisible { bar.setStatus(message) }
    }

    @objc private func askAboutLast() {
        guard let sel = lastSelection else { return }
        askGemini(sel)
    }

    @objc private func openNotes() { notes.openWindow() }

    @objc private func editGeminiKey() {
        let alert = NSAlert()
        alert.messageText = "Gemini API key"
        alert.informativeText = """
        Paste a Google AI Studio key (aistudio.google.com/apikey). HoverRead keeps it in your Keychain as         GEMINI_API_KEY, never in a file.\(GeminiClient.keyFromEnvironment ? "\n\nThe GEMINI_API_KEY environment variable is set and is used instead while it is." : "")
        """
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = GeminiClient.apiKey() == nil ? "API key" : "•••••••• (leave empty to keep)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if GeminiClient.apiKey() != nil, !GeminiClient.keyFromEnvironment { alert.addButton(withTitle: "Remove Key") }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            if !GeminiClient.saveKey(key) {
                let fail = NSAlert()
                fail.messageText = "The Keychain refused to store the key."
                fail.runModal()
            }
        case .alertThirdButtonReturn:
            GeminiClient.saveKey(nil)
        default: break
        }
    }

    @objc private func editGeminiModel() {
        let alert = NSAlert()
        alert.messageText = "Gemini model"
        alert.informativeText = "The model ID used for Ask Gemini, smart skim and cards. Default: \(GeminiReview.defaultModel)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = GeminiClient.model
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Default")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let id = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) }) {
                UserDefaults.standard.set(id, forKey: "geminiModel")
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.removeObject(forKey: "geminiModel")
        default: break
        }
    }

    // MARK: - Mini player: save and copy

    /// The selection being read, or one made from the last reading's text.
    private var currentReading: CapturedSelection? {
        if let reading, reading.text == speech.lastRequest?.raw || speech.lastRequest == nil { return reading }
        guard let r = speech.lastRequest else { return nil }
        return CapturedSelection(text: r.raw, bounds: nil, appName: "HoverRead", bundleID: nil, pid: 0,
                                 windowTitle: r.title, source: .clipboard, label: r.title)
    }

    // MARK: - Practice

    @objc private func openPractice() { practice.openWindow() }

    /// Starts an exercise from a passage, after a one-time notice of what is sent to Google (R7.2).
    private func startPractice(text: String, title: String?, url: String?) -> String {
        guard GeminiClient.apiKey() != nil else { return "Practice needs a Gemini key: see Settings" }
        if !practice.noticeShown {
            let alert = NSAlert()
            alert.messageText = "Practice sends this passage to Google"
            alert.informativeText = "Gemini writes an exercise from the passage you selected. Later it also gets your explanations (to grade them) and your questions to the teacher. Your code, reflections, confidence and scores stay on this Mac."
            alert.addButton(withTitle: "Make an exercise")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return "Cancelled" }
            practice.noticeShown = true
        }
        return practice.make(text: text, title: title, url: url)
    }

    private func saveReadingForReview() -> String {
        guard let sel = currentReading else { return "" }
        switch review.add(sel, automatic: false) {
        case .added: return "Saved for review"
        case .alreadySaved: return "Already in reviews"
        case .tooShort: return "Too short for cards"
        }
    }

    /// Copies the reading as Markdown: a skim's passages quoted under their headings, with the link.
    private func copyReadingAsNote() -> String {
        guard let sel = currentReading else { return "" }
        let title = sel.pageTitle ?? sel.windowTitle ?? sel.label
        let note: String
        if let skim = sel.skim {
            note = Skim.markdown(skim, title: title, url: sel.url)
        } else {
            note = "# \(title ?? "From HoverRead")\n" + (sel.url.map { "\n<\($0)>\n" } ?? "") + "\n" + MathTeX.markdown(sel.text) + "\n"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(note, forType: .string)
        return "Copied as Markdown"
    }

    @objc private func toggleTranscript() { transcript.isEnabled.toggle() }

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
        let apple = AppleCardWriter.status
        for (writer, title) in [(ReviewCenter.CardWriter.apple, "Apple Intelligence (on this Mac)"),
                                (.onDevice, "HoverRead's sentence picker (on this Mac)"),
                                (.gemini, "Gemini (sends the page text to Google)")] {
            let i = item(title, #selector(chooseCardWriter(_:)))
            i.representedObject = writer.rawValue
            i.state = review.cardWriter == writer ? .on : .off
            if writer == .apple, case .unavailable(let why) = apple { i.isEnabled = false; i.toolTip = why }
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(item("Play the reminder sound", #selector(playChime)))
        sub.addItem(item("Show the reminder now", #selector(showReminder)))
        settings.submenu = sub
        menu.addItem(settings)
    }

    @objc private func openReview() { review.openWindow(start: false) }

    // MARK: - Lessons from links

    @objc private func lessonFromLink() {
        let alert = NSAlert()
        alert.messageText = "Make a lesson from a link"
        alert.informativeText = "HoverRead opens the page out of sight (no cookies or logins), takes the article and makes cards from it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "https://…"
        if let clip = NSPasteboard.general.string(forType: .string), LinkReader.normalize(clip) != nil, clip.count < 2000 {
            field.stringValue = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        alert.accessoryView = field
        alert.addButton(withTitle: "Make Lesson")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let raw = field.stringValue
        Task { await self.addLesson(fromLink: raw, openWindow: true) }
    }

    /// Reads the article at `raw` and saves it as a lesson. Returns an API-style result.
    @discardableResult
    private func addLesson(fromLink raw: String, openWindow: Bool) async -> (Int, Any) {
        guard let url = LinkReader.normalize(raw) else { return (400, ["error": LinkReader.Failure.badURL.localizedDescription]) }
        review.notice = "Reading \(url.host() ?? "the page")…"
        if openWindow { review.openWindow() }
        do {
            let page = try await LinkReader().read(url)
            switch review.addArticle(text: page.text, title: page.title, url: page.url) {
            case .added(let l):
                review.notice = "Added “\(l.title)” (\(page.words) words)."
                return (200, ["status": "added", "id": l.id.uuidString, "title": l.title])
            case .alreadySaved(let l):
                review.notice = "“\(l.title)” is already in your lessons."
                return (200, ["status": "already saved", "id": l.id.uuidString, "title": l.title])
            case .tooShort:
                review.notice = "That page is too short for cards."
                return (422, ["error": "too short for cards"])
            }
        } catch {
            review.notice = error.localizedDescription
            return (422, ["error": error.localizedDescription])
        }
    }

    // MARK: - Clipboard mode

    /// Reads whatever text is on the clipboard (works without the Accessibility permission).
    private func readClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        let sel = CapturedSelection(text: text, bounds: nil, appName: "Clipboard", bundleID: nil, pid: 0,
                                    windowTitle: nil, source: .clipboard, label: "Clipboard")
        lastSelection = sel
        bar.show(sel)
        bar.speak()
    }

    @objc private func readClipboardItem() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.readClipboard() }
    }

    // MARK: - Saving audio

    @objc private func saveAudio() {
        guard let sel = lastSelection else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        let base = ObsidianNote.cleanName(sel.pageTitle ?? sel.section ?? ReviewCenter.title(for: sel.text))
        panel.nameFieldStringValue = (base.isEmpty ? "HoverRead" : base) + ".m4a"
        panel.message = "HoverRead reads it into an audio file with your current voice. A long article takes a few minutes."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = sel.text, filter = filterMode
        exportProgress = 0
        updateIcon()
        exportTask = Task { [weak self] in
            guard let self else { return }
            do {
                let audio = try await self.speech.export(text, filter: filter) { [weak self] p in
                    self?.exportProgress = p
                    self?.updateIcon()
                }
                try AudioFileWriter.writeM4A(audio, to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch is CancellationError {
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't save the audio"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
            self.exportTask = nil
            self.exportProgress = nil
            self.updateIcon()
        }
    }

    @objc private func cancelExport() { exportTask?.cancel() }

    // MARK: - Obsidian

    private func addObsidianMenu(to menu: NSMenu) {
        let top = NSMenuItem(title: "Obsidian", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if let vault = obsidian.vault {
            let where_ = NSMenuItem(title: "Vault: \(vault.lastPathComponent) (notes in HoverRead/)", action: nil, keyEquivalent: "")
            where_.isEnabled = false
            sub.addItem(where_)
            sub.addItem(item("Sync now", #selector(obsidianSync)))
            let graph = item(obsidian.buildingGraph ? "Building knowledge graph…" : "Build knowledge graph with Gemini", #selector(obsidianGraph))
            graph.isEnabled = !obsidian.buildingGraph
            graph.toolTip = "Sends each lesson's title, summary and key terms (not the page text) to Gemini, which links them into concept notes."
            sub.addItem(graph)
            if let built = obsidian.graph?.built {
                let info = NSMenuItem(title: "\(obsidian.graph?.concepts.count ?? 0) concepts, built \(built.formatted(.relative(presentation: .named)))", action: nil, keyEquivalent: "")
                info.isEnabled = false
                info.indentationLevel = 1
                sub.addItem(info)
            }
            sub.addItem(item("Show notes in Finder", #selector(obsidianReveal)))
            sub.addItem(.separator())
            sub.addItem(item("Choose another vault…", #selector(obsidianChoose)))
            sub.addItem(item("Stop syncing", #selector(obsidianStop)))
        } else {
            sub.addItem(item("Sync lessons to an Obsidian vault…", #selector(obsidianChoose)))
        }
        top.submenu = sub
        menu.addItem(top)
    }

    @objc private func obsidianChoose() { _ = obsidian.chooseVault() }
    @objc private func obsidianStop() { obsidian.disconnect() }
    @objc private func obsidianSync() { obsidian.syncNow() }
    @objc private func obsidianReveal() {
        if let folder = obsidian.folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    }
    @objc private func obsidianGraph() {
        Task {
            do {
                let n = try await obsidian.buildGraph()
                review.notice = "Knowledge graph: \(n) concepts written to your vault."
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't build the knowledge graph"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    // MARK: - Local API and hoverread:// links

    private func addAPIMenu(to menu: NSMenu) {
        let top = NSMenuItem(title: "Local API (Shortcuts, scripts)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let on = item("Allow local apps to control HoverRead", #selector(toggleAPI))
        on.state = api.enabled ? .on : .off
        sub.addItem(on)
        let info = NSMenuItem(title: "http://127.0.0.1:\(LocalAPI.port)/v1/… with the token", action: nil, keyEquivalent: "")
        info.isEnabled = false
        sub.addItem(info)
        sub.addItem(item("Copy token", #selector(copyAPIToken)))
        sub.addItem(item("Copy example curl command", #selector(copyAPIExample)))
        sub.addItem(item("Make a new token", #selector(newAPIToken)))
        top.submenu = sub
        menu.addItem(top)
    }

    @objc private func toggleAPI() { api.enabled.toggle() }
    @objc private func newAPIToken() { api.newToken() }
    @objc private func copyAPIToken() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(api.token, forType: .string)
    }
    @objc private func copyAPIExample() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("""
        curl -s -X POST http://127.0.0.1:\(LocalAPI.port)/v1/speak -H "Authorization: Bearer \(api.token)" -d '{"text":"Hello from HoverRead"}'
        """, forType: .string)
    }

    private func handleAPI(_ r: LocalHTTP.Request) async -> (Int, Any) {
        let iso = ISO8601DateFormatter()
        switch (r.method, r.path) {
        case ("GET", "/v1/status"):
            return (200, ["speaking": speech.isSpeaking, "lessons": review.lessons.count, "due": review.due.count, "notes": notes.total,
                          "practiceDue": practice.dueCount, "practiceMaking": practice.making.count,
                          "accessibility": AXIsProcessTrusted()])
        case ("POST", "/v1/speak"):
            guard let text = r.json?["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return (400, ["error": "Send {\"text\": \"...\"}"]) }
            speech.speak(String(text.prefix(200_000)), filter: filterMode)
            return (202, ["status": "speaking"])
        case ("POST", "/v1/stop"):
            speech.stop()
            return (200, ["status": "stopped"])
        case ("POST", "/v1/read-article"):
            guard AXIsProcessTrusted() else { return (403, ["error": "Needs the Accessibility permission"]) }
            monitor.readArticle()
            return (202, ["status": "reading the front window's article"])
        case ("GET", "/v1/lessons"):
            return (200, ["lessons": review.lessons.map { l -> [String: Any] in
                var o: [String: Any] = ["id": l.id.uuidString, "title": l.displayTitle, "cards": l.questions.count,
                                        "due": iso.string(from: l.schedule.due), "reviews": l.history.count]
                if let u = l.url { o["url"] = u }
                if let s = l.summary { o["summary"] = s }
                return o
            }])
        case ("POST", "/v1/lessons"):
            let json = r.json ?? [:]
            if let text = json["text"] as? String {
                switch review.addArticle(text: text, title: json["title"] as? String, url: json["url"] as? String,
                                         appName: json["app"] as? String ?? "Local API") {
                case .added(let l): return (200, ["status": "added", "id": l.id.uuidString, "title": l.title])
                case .alreadySaved(let l): return (200, ["status": "already saved", "id": l.id.uuidString, "title": l.title])
                case .tooShort: return (422, ["error": "too short for cards (25 words or more)"])
                }
            }
            if let url = json["url"] as? String { return await addLesson(fromLink: url, openWindow: false) }
            return (400, ["error": "Send {\"url\": \"...\"} or {\"text\": \"...\", \"title\": \"...\"}"])
        case ("POST", "/v1/practice"):
            let json = r.json ?? [:]
            guard let text = json["text"] as? String, text.split(whereSeparator: \.isWhitespace).count >= PracticeDetector.minimumWords
            else { return (400, ["error": "Send {\"text\": \"...\"} with \(PracticeDetector.minimumWords) words or more"]) }
            guard GeminiClient.apiKey() != nil else { return (422, ["error": "Practice needs a Gemini key"]) }
            practice.noticeShown = true // asking for it through the API is consent enough
            return (202, ["status": practice.make(text: text, title: json["title"] as? String, url: json["url"] as? String)])
        case (_, "/v1/status"), (_, "/v1/speak"), (_, "/v1/stop"), (_, "/v1/read-article"), (_, "/v1/lessons"), (_, "/v1/practice"):
            return (405, ["error": "Method not allowed"])
        default:
            return (404, ["error": "Unknown endpoint"])
        }
    }

    /// hoverread://speak?text=…, hoverread://review, hoverread://lesson?url=…, hoverread://read-clipboard
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "hoverread" {
            let query = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
            switch url.host() ?? "" {
            case "speak":
                if let text = query["text"], !text.isEmpty { speech.speak(String(text.prefix(200_000)), filter: filterMode) }
            case "stop": speech.stop()
            case "review": review.openWindow(start: query["start"] != nil)
            case "lesson":
                if let link = query["url"] { Task { await self.addLesson(fromLink: link, openWindow: true) } }
            case "read-clipboard": readClipboard()
            case "notes": notes.openWindow()
            default: break
            }
        }
    }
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
        if speech.isSpeaking { speech.setPace(p); return } // carry on at the new speed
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
        reading = sel
        speech.speak(sel.text, filter: filterMode, locator: sel.locator,
                     title: sel.pageTitle ?? sel.label ?? sel.appName, isSkim: sel.skim != nil)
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

    @objc private func readChapter() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.monitor.readPage(chapter: true) }
    }

    /// Reads one chapter of a PDF book straight away (a click in the mini player's contents, or Next chapter).
    private func readBookUnit(_ pos: BookPosition) {
        let base = currentReading
        DispatchQueue.global(qos: .userInitiated).async {
            let text = pos.book.text(ofUnit: pos.unit)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var sel = CapturedSelection(text: text, bounds: nil, appName: base?.appName ?? "PDF", bundleID: base?.bundleID,
                                            pid: base?.pid ?? 0, windowTitle: base?.windowTitle ?? pos.book.url.lastPathComponent,
                                            source: .accessibility, label: pos.book.label(ofUnit: pos.unit))
                sel.pageTitle = pos.book.title(ofUnit: pos.unit)
                sel.book = BookPosition(book: pos.book, unit: pos.unit, wholeUnit: true)
                self.lastSelection = sel
                self.reading = sel
                self.bar.hide()
                self.speech.speak(sel.text, filter: self.filterMode, title: sel.pageTitle)
                self.review.listening(to: sel)
            }
        }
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
