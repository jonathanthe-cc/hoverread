import AppKit
import HoverReadCore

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

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    withExtendedLifetime(delegate) { app.run() }
}
