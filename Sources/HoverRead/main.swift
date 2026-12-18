import AppKit
import HoverReadCore

// `HoverRead --render-review <dir>`: draws the review screens to PNGs (cards from <dir>/page.txt).
if let i = CommandLine.arguments.firstIndex(of: "--render-review"), CommandLine.arguments.count > i + 1 {
    _ = NSApplication.shared
    MainActor.assumeIsolated { ReviewSnapshots.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
    exit(0)
}

// `HoverRead --render-notes <dir>`: draws the notes window and the Ask Gemini panel to PNGs.
if let i = CommandLine.arguments.firstIndex(of: "--render-notes"), CommandLine.arguments.count > i + 1 {
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        NotesSnapshots.render(to: dir)
        AskSnapshots.render(to: dir)
    }
    exit(0)
}

// `HoverRead --ask-gemini <passage.txt> [question]`: streams an Ask Gemini answer to the terminal.
if let i = CommandLine.arguments.firstIndex(of: "--ask-gemini"), CommandLine.arguments.count > i + 1 {
    let passage = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
    let question = CommandLine.arguments.count > i + 2 ? CommandLine.arguments[i + 2] : GeminiAsk.QuickPrompt.explain.question(language: "English")
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        let start = Date()
        var first: TimeInterval?
        var chunks = 0
        do {
            for try await event in GeminiClient.stream(GeminiAsk.request(passage: passage, source: "Terminal", history: [], question: question, model: GeminiClient.model)) {
                switch event {
                case .text(let t):
                    if first == nil { first = Date().timeIntervalSince(start) }
                    chunks += 1
                    print(t, terminator: "")
                    fflush(stdout)
                case .stopped(let r): print("\n[stopped: \(GeminiAsk.describe(stop: r))]")
                case .error(let m): print("\n[error: \(m)]")
                }
            }
            print(String(format: "\n\n%@: %d chunks, first text after %.2fs, done in %.2fs", GeminiClient.model, chunks, first ?? -1, Date().timeIntervalSince(start)))
        } catch { print("FAIL: \(AskPanel.explain(error))") }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `HoverRead --gemini-models`: the models your key can use.
if CommandLine.arguments.contains("--gemini-models") {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do { print(try await GeminiClient.models().joined(separator: "\n")) } catch { print("FAIL: \(error.localizedDescription)") }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `HoverRead --practice-setup`: downloads HoverRead's own Python, numpy and pandas (about 200 MB).
if CommandLine.arguments.contains("--practice-setup") {
    do { try PythonRunner().install(); print("Python: ready") } catch { print("FAIL: \(error.localizedDescription)") }
    print("Go:", GoRunner().missing ?? "ready")
    exit(0)
}

// `HoverRead --practice <passage.txt> [python|go] [--model id]`: writes an exercise from a passage, runs it and shows it.
// `HoverRead --practice-set <passages.json> <out folder> [--model id] [--only id,id] [--per-minute 4]`: the same for a whole set. Run it again to continue.
if CommandLine.arguments.contains("--practice") || CommandLine.arguments.contains("--practice-set") {
    PracticeTool.run(CommandLine.arguments)
}

// `HoverRead --practice-demo <record.json> [--auto <folder>]`: the Practice window on an M0 exercise (see PracticeDemo).
if CommandLine.arguments.contains("--practice-demo") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    MainActor.assumeIsolated { PracticeDemo.start(CommandLine.arguments) }
    app.run()
}

// `HoverRead --review-gemini <page.txt>`: asks Gemini for cards for a page and grades a sample answer.
if let i = CommandLine.arguments.firstIndex(of: "--review-gemini"), CommandLine.arguments.count > i + 1 {
    let text = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let start = Date()
            let data = try await GeminiClient.generate(GeminiReview.questionsRequest(title: "Basic concepts of flexbox", text: text, focus: nil))
            guard let cards = GeminiReview.parseQuestions(data) else { print("FAIL: unusable cards"); exit(1) }
            print(String(format: "%d cards from %@ in %.1fs", cards.count, GeminiClient.model, Date().timeIntervalSince(start)))
            for c in cards { print("[\(c.kind)] \(c.prompt)\n   → \(c.answer) \(c.options) \(c.accepted) \(c.keyPoints)") }
            if let explain = cards.first(where: { $0.kind == .explain }) {
                let g = try await GeminiClient.generate(GeminiReview.gradeRequest(explain, answer: "Flexbox lays items out in one direction at a time."))
                print("grade:", GeminiReview.parseGrade(g).map { "\($0.score) \($0.feedback) missed: \($0.missed.count)" } ?? "FAIL")
            }
        } catch { print("FAIL: \(error.localizedDescription)") }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `HoverRead --review-apple <page.txt>`: the same with Apple's on-device model.
if let i = CommandLine.arguments.firstIndex(of: "--review-apple"), CommandLine.arguments.count > i + 1 {
    let text = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        print("status: \(AppleCardWriter.status)")
        do {
            let start = Date()
            let deck = try await AppleCardWriter.deck(title: "Basic concepts of flexbox", text: text, focus: nil)
            let cards = GeminiReview.verifyQuotes(deck.questions, in: text)
            print(String(format: "%d cards in %.1fs, %d quotes found on the page", cards.count, Date().timeIntervalSince(start),
                         cards.filter { $0.quote != nil }.count))
            print("summary:", deck.summary ?? "-")
            for c in cards { print("[\(c.kind)] \(c.prompt)\n   → \(c.answer) \(c.options) \(c.keyPoints)") }
            if let explain = cards.first(where: { $0.kind == .explain }) {
                let g = try await AppleCardWriter.grade(explain, answer: "Flexbox lays items out in one direction at a time.")
                print("grade: \(g.score) \(g.feedback) missed: \(g.missed.count)")
            }
        } catch { print("FAIL: \(error.localizedDescription)") }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `HoverRead --render-transcript <dir> [book.pdf unit]`: draws the transcript mini player to PNGs;
// with a PDF, mid-way through that chapter, with the contents sidebar.
if let i = CommandLine.arguments.firstIndex(of: "--render-transcript"), CommandLine.arguments.count > i + 1 {
    _ = NSApplication.shared
    let args = CommandLine.arguments
    let book = args.count > i + 3 ? PDFBook.open(URL(fileURLWithPath: args[i + 2])).map { BookPosition(book: $0, unit: Int(args[i + 3]) ?? 0, wholeUnit: true) } : nil
    MainActor.assumeIsolated { TranscriptPlayer.renderSnapshots(to: URL(fileURLWithPath: args[i + 1]), book: book) }
    exit(0)
}

// `HoverRead --skim <page.txt> [gemini|auto|apple|onDevice] [brief|standard|detailed]`: a smart skim of a page.
if let i = CommandLine.arguments.firstIndex(of: "--skim"), CommandLine.arguments.count > i + 1 {
    let args = CommandLine.arguments
    let text = (try? String(contentsOfFile: args[i + 1], encoding: .utf8)) ?? ""
    let engine = args.count > i + 2 ? SkimEngine(rawValue: args[i + 2]) ?? .defaultEngine : .defaultEngine
    let length = args.count > i + 3 ? Skim.Length(rawValue: args[i + 3]) ?? .standard : .standard
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let start = Date()
            let out = try await SkimWriter.skim(title: nil, text: text, length: length, engine: engine)
            let r = out.result
            print(String(format: "%@ by %@ in %.1fs", r.label, out.engine.shortName, Date().timeIntervalSince(start)))
            if let note = out.note { print("note:", note) }
            print("summary:", r.summary ?? "-")
            for p in r.passages { print("— [\(p.heading ?? "")] blocks \(p.blocks) \(p.why ?? "")\n  \(p.text.prefix(160).replacingOccurrences(of: "\n", with: " "))") }
        } catch { print("FAIL: \(error.localizedDescription)") }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `HoverRead --read-link <url> <out.txt>`: reads a link's article the way "Make a lesson from a link" does.
if let i = CommandLine.arguments.firstIndex(of: "--read-link"), CommandLine.arguments.count > i + 2 {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let start = Date()
            var out: String
            do {
                guard let url = LinkReader.normalize(CommandLine.arguments[i + 1]) else { throw LinkReader.Failure.badURL }
                let page = try await LinkReader().read(url)
                out = String(format: "time: %.1fs\n", Date().timeIntervalSince(start))
                    + "title: \(page.title)\nwords: \(page.words)\nurl: \(page.url)\n---\n\(page.text)\n"
            } catch { out = "FAIL: \(error.localizedDescription)\n" }
            try? out.write(toFile: CommandLine.arguments[i + 2], atomically: true, encoding: .utf8)
            exit(0)
        }
        app.run()
    }
}

// `HoverRead --blog-check <url>...`: loads each page like "Make a lesson from a link" and says whether
// an automatic skim would start on it, and why.
if let i = CommandLine.arguments.firstIndex(of: "--blog-check"), CommandLine.arguments.count > i + 1 {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            for arg in CommandLine.arguments[(i + 1)...] {
                guard let url = LinkReader.normalize(arg) else { print("\(arg): bad address"); continue }
                do {
                    let page = try await LinkReader().read(url)
                    let v = BlogDetector.check(url: arg, title: page.title, text: page.text)
                    print("\(v.isBlog ? "SKIM" : "skip")  score \(v.score)  \(page.words) words  \(arg)\n      \(v.reasons.joined(separator: ", "))")
                } catch { print("\(arg): \(error.localizedDescription)") }
            }
            exit(0)
        }
        app.run()
    }
}

// `HoverRead --obsidian-export <vault>`: writes the saved lessons (and graph, if built) into a vault folder.
if let i = CommandLine.arguments.firstIndex(of: "--obsidian-export"), CommandLine.arguments.count > i + 1 {
    MainActor.assumeIsolated {
        let review = ReviewCenter(speech: SpeechController(voices: VoiceSettings()))
        let sync = ObsidianSync(review: review)
        let previous = sync.vault
        sync.vault = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
        if CommandLine.arguments.contains("--graph") {
            Task { @MainActor in
                do { print("graph: \(try await sync.buildGraph()) concepts") } catch { print("FAIL graph: \(error.localizedDescription)") }
                print("wrote \(sync.syncNow()) notes for \(review.lessons.count) lessons")
                sync.vault = previous
                exit(0)
            }
            NSApplication.shared.run()
        }
        print("wrote \(sync.syncNow()) notes for \(review.lessons.count) lessons")
        sync.vault = previous
    }
    exit(0)
}

// `HoverRead --export-audio <in.txt> <out.m4a>`: "Save as audio" without the menu.
if let i = CommandLine.arguments.firstIndex(of: "--export-audio"), CommandLine.arguments.count > i + 2 {
    MainActor.assumeIsolated {
        let text = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
        let speech = SpeechController(voices: VoiceSettings())
        Task { @MainActor in
            let start = Date()
            do {
                let audio = try await speech.export(text, filter: .smart) { _ in }
                try AudioFileWriter.writeM4A(audio, to: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
                print(String(format: "%.1fs of audio in %.1fs", audio.duration, Date().timeIntervalSince(start)))
            } catch { print("FAIL: \(error.localizedDescription)") }
            exit(0)
        }
        NSApplication.shared.run()
    }
}

// `HoverRead --skip-test`: reads a three-section text muted, skips forward, back and changes speed,
// and prints which sentence is playing after each step.
if CommandLine.arguments.contains("--skip-test") {
    MainActor.assumeIsolated {
        let speech = SpeechController(voices: VoiceSettings())
        speech.mute()
        let section = { (n: String) in "# \(n)\n\n" + (1...8).map { "\(n) sentence \($0) is a little longer so that it takes a while to say aloud." }.joined(separator: " ") }
        let text = ["Alpha", "Bravo", "Charlie"].map(section).joined(separator: "\n\n")
        let pace = speech.voices.pace
        speech.speak(text, filter: .smart)
        @MainActor func now() -> String { speech.nowPlaying()?.sentenceText ?? "-" }
        let steps: [(Double, String, @MainActor () -> Void)] = [
            (6, "start", {}),
            (0, "next", { speech.skip(sections: 1) }),
            (2.5, "after next", {}),
            (0, "next", { speech.skip(sections: 1) }),
            (6, "after next", {}),
            (0, "back", { speech.skip(sections: -1) }),
            (2.5, "after back (start of this section)", {}),
            (0, "back", { speech.skip(sections: -1) }),
            (2.5, "after back again (previous section)", {}),
            (0, "faster", { speech.stepPace(1) }),
            (2.5, "after faster", {}),
        ]
        Task { @MainActor in
            for (wait, label, action) in steps {
                action()
                try? await Task.sleep(for: .seconds(wait))
                if wait > 0 { print("\(label): \(now()) (pace \(speech.voices.pace.rawValue))") }
            }
            speech.voices.pace = pace
            exit(0)
        }
        NSApplication.shared.run()
    }
}

// `HoverRead --self-test`: runs filter → chunking → Phonon synthesis without playing audio,
// to check the bundled runtime and model from inside the built app.
if CommandLine.arguments.contains("--self-test") {
    let sample = """
    | Model | Size |
    |---|---|
    | Phonon | 40M |
    **Note:** the [docs](https://example.com) say it runs → fully on device.
    """
    let filtered = SmartFilter.apply(sample)
    print("filtered: \(filtered)")
    guard let runtime = ModelLocator.runtime(), let model = ModelLocator.modelDirectory() else {
        print("FAIL: runtime \(ModelLocator.runtime()?.path ?? "missing"), model \(ModelLocator.modelDirectory()?.path ?? "missing")")
        exit(1)
    }
    print("runtime: \(runtime.path)\nmodel: \(model.path)")
    let catalog = VoiceCatalog.load()
    print("voices: \(catalog.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))")
    let engine = PhononEngine(runtime: runtime, model: model, voiceCatalog: VoiceCatalog.directory())
    let semaphore = DispatchSemaphore(value: 0)
    var ok = true
    Task.detached {
        for (text, lang) in TextChunker.sentences(filtered).map({ ($0, TextChunker.language(of: $0)) })
            + [("Bonjour, ceci est un petit test.", "fr")] {
            let start = Date()
            do {
                let audio = try await engine.synthesize(text, language: lang)
                print(String(format: "  [%@] %.2fs audio in %.2fs: %@", lang, audio.duration, Date().timeIntervalSince(start), text))
            } catch {
                print("  FAIL [\(lang)] \(text): \(error)"); ok = false
            }
        }
        // A catalog voice with Expressive delivery and Faster pace.
        if let zoey = catalog["en"]?.first(where: { $0.name == "Zoey" }) {
            let start = Date()
            do {
                let audio = try await engine.synthesize("Wait, you actually finished it? That's amazing!", language: "en",
                    options: .init(voiceID: zoey.id, temperature: Delivery.expressive.temperature,
                                   seed: 12345, durationDelta: Pace.faster.durationDelta))
                print(String(format: "  [en, Zoey, expressive, faster] %.2fs audio in %.2fs", audio.duration, Date().timeIntervalSince(start)))
            } catch { print("  FAIL voice test: \(error)"); ok = false }
        } else { print("  FAIL: Zoey not in local catalog"); ok = false }
        semaphore.signal()
    }
    semaphore.wait()
    exit(ok ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--dump-ax"), CommandLine.arguments.count > i + 2,
   let pid = pid_t(CommandLine.arguments[i + 1]) {
    AXDump.run(pid: pid, to: CommandLine.arguments[i + 2])
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--probe-text"), CommandLine.arguments.count > i + 2,
   let pid = pid_t(CommandLine.arguments[i + 1]) {
    AXDump.probeText(pid: pid, to: CommandLine.arguments[i + 2])
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--dump-web"), CommandLine.arguments.count > i + 2,
   let pid = pid_t(CommandLine.arguments[i + 1]) {
    AXDump.web(pid: pid, to: CommandLine.arguments[i + 2])
    exit(0)
}

// Developer aid: `--read-article <pid> <file> [y]` runs the article reader on that app's largest
// web area (optionally the section at screen y) and writes the label, note and text, with timing.
if let i = CommandLine.arguments.firstIndex(of: "--read-article"), CommandLine.arguments.count > i + 2,
   let pid = pid_t(CommandLine.arguments[i + 1]) {
    let y = CommandLine.arguments.count > i + 3 ? Double(CommandLine.arguments[i + 3]).map { CGFloat($0) } : nil
    let start = Date()
    var out: String
    let reader = SelectionReader()
    switch reader.readArticleForTesting(pid: pid, sectionAt: y) {
    case .selection(let sel):
        out = String(format: "time: %.2fs\n", Date().timeIntervalSince(start))
            + "label: \(sel.label ?? "-")\nnote: \(sel.detail ?? "-")\n---\n\(sel.text)\n"
    default:
        out = "nothing\n"
    }
    out = reader.debugNote + "\n" + out
    try? out.write(toFile: CommandLine.arguments[i + 2], atomically: true, encoding: .utf8)
    exit(0)
}

// Developer aid: `--chapters <file.pdf> [unit]` prints the chapters ⌃⌥C reads (and their sections),
// or with a unit number, the text read for that chapter.
if let i = CommandLine.arguments.firstIndex(of: "--chapters"), CommandLine.arguments.count > i + 1 {
    guard let book = PDFBook.open(URL(fileURLWithPath: CommandLine.arguments[i + 1])) else { print("no chapters"); exit(1) }
    if CommandLine.arguments.count > i + 2, let u = Int(CommandLine.arguments[i + 2]) {
        print(book.text(ofUnit: u))
    } else {
        print("\(book.units.count) \(book.unitName.lowercased())s, \(book.pageCount) pages")
        for (u, entry) in book.units.enumerated() {
            let e = book.entries[entry]
            print(String(format: "%3d  p%-4d %@%@", u, e.page + 1, String(repeating: "  ", count: e.level), e.title))
            for s in book.sections(ofUnit: u) { print("           \(String(repeating: "  ", count: book.entries[s].level))· \(book.entries[s].title)") }
        }
    }
    exit(0)
}

// Developer aid: `--read-page <pid> <output file>` runs the ⌃⌥A reader against that app
// (pointer ignored) and writes the label, length and the first and last 60 characters.
if let i = CommandLine.arguments.firstIndex(of: "--read-page"), CommandLine.arguments.count > i + 2,
   let pid = pid_t(CommandLine.arguments[i + 1]) {
    let out: String
    if case .selection(let sel) = SelectionReader().readPage(at: CGPoint(x: -100_000, y: -100_000), fallbackPID: pid) {
        let flat = sel.text.replacingOccurrences(of: "\n", with: " ⏎ ")
        out = "label: \(sel.label ?? "-")\nchars: \(sel.text.count)\nstart: \(flat.prefix(60))\nend: \(flat.suffix(60))\n"
    } else {
        out = "nothing\n"
    }
    try? out.write(toFile: CommandLine.arguments[i + 2], atomically: true, encoding: .utf8)
    exit(0)
}

// Developer aid: `--demo-read <pid> <file> <seconds> [y]` reads that app's web article (or the
// section at screen y) aloud but muted, runs the reading marker, and logs what it highlights.
if let i = CommandLine.arguments.firstIndex(of: "--demo-read"), CommandLine.arguments.count > i + 3,
   let pid = pid_t(CommandLine.arguments[i + 1]), let seconds = Double(CommandLine.arguments[i + 3]) {
    let path = CommandLine.arguments[i + 2]
    let y = CommandLine.arguments.count > i + 4 ? Double(CommandLine.arguments[i + 4]).map { CGFloat($0) } : nil
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var lines: [String] = []
        let speech = SpeechController(voices: VoiceSettings())
        speech.mute()
        let marker = ReadingMarker(speech: speech)
        marker.log = { lines.append($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSRunningApplication(processIdentifier: pid)?.activate()
            if CommandLine.arguments.contains("--select-all") { // native text: select everything in the focused view
                let app = AXUIElementCreateApplication(pid)
                var focused: CFTypeRef?
                AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
                var count: CFTypeRef?
                if let focused, AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXNumberOfCharactersAttribute as CFString, &count) == .success,
                   let n = count as? Int {
                    var range = CFRange(location: 0, length: n)
                    AXUIElementSetAttributeValue(focused as! AXUIElement, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &range)!)
                }
                Thread.sleep(forTimeInterval: 0.3)
            }
            if CommandLine.arguments.contains("--web-select-all") { // a real ⌘A keypress, as you'd do in a browser
                let src = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 0x00, keyDown: down) // "a"
                    e?.flags = .maskCommand
                    e?.post(tap: .cghidEventTap)
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
            let reader = SelectionReader()
            let started = Date()
            let outcome = CommandLine.arguments.contains("--web-select-all")
                ? reader.readFocused(restoreTables: false, articleOnWeb: true)
                : CommandLine.arguments.contains("--select-all")
                ? reader.readFocused(restoreTables: false) : reader.readArticleForTesting(pid: pid, sectionAt: y)
            lines.append(String(format: "read in %.2fs", Date().timeIntervalSince(started)))
            guard case .selection(let sel) = outcome else {
                try? "nothing to read\n".write(toFile: path, atomically: true, encoding: .utf8); exit(1)
            }
            lines.append("label: \(sel.label ?? "-"), locator: \(sel.locator == nil ? "none" : "yes"), words: \(sel.text.split(separator: " ").count)")
            lines.append("starts: " + String(sel.text.prefix(160)).replacingOccurrences(of: "\n", with: " / "))
            speech.speak(sel.text, filter: .smart, locator: sel.locator)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            exit(0)
        }
        withExtendedLifetime((speech, marker)) { app.run() }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    withExtendedLifetime(delegate) { app.run() }
}
