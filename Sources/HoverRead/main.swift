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

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    withExtendedLifetime(delegate) { app.run() }
}
