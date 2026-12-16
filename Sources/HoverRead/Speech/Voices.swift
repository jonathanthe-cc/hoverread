import Foundation
import Combine
import HoverReadCore

/// One voice of the Phonon voice catalog (gradium/phonon-voices, Apache-2.0), stored locally.
struct Voice: Identifiable, Hashable {
    let id: String          // catalog voice ID; "" = the model's built-in voice
    let name: String
    let language: String
    let locale: String
    let gender: String
    let age: String
    let description: String

    static func builtIn(language: String) -> Voice {
        Voice(id: "", name: "Built-in", language: language, locale: language, gender: "", age: "",
              description: "The model's own default voice.")
    }

    var isBuiltIn: Bool { id.isEmpty }

    /// "female · Young Adult · en-gb"
    var detail: String {
        [gender, age, locale].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum VoiceCatalog {
    static var installedURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HoverRead/voices", isDirectory: true)
    }

    /// `HOVERREAD_VOICES_DIR`, else Application Support. Holds voices.jsonl and voices/*.safetensors.
    static func directory() -> URL? {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["HOVERREAD_VOICES_DIR"] {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        candidates.append(installedURL)
        return candidates.map { $0.resolvingSymlinksInPath() }.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("voices.jsonl").path)
        }
    }

    /// Voices whose file is present, for the languages the model speaks, grouped by language.
    static func load() -> [String: [Voice]] {
        guard let dir = directory(),
              let data = try? String(contentsOf: dir.appendingPathComponent("voices.jsonl"), encoding: .utf8) else { return [:] }
        var byLanguage: [String: [Voice]] = [:]
        for line in data.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let file = obj["filename"] as? String, let id = obj["voice_id"] as? String,
                  let name = obj["name"] as? String, let lang = obj["language"] as? String,
                  TextChunker.supportedLanguages.contains(lang),
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path) else { continue }
            byLanguage[lang, default: []].append(Voice(
                id: id, name: name, language: lang,
                locale: obj["locale"] as? String ?? lang,
                gender: (obj["gender"] as? String ?? "").lowercased(),
                age: obj["age"] as? String ?? "",
                description: obj["description"] as? String ?? ""))
        }
        for lang in byLanguage.keys {
            byLanguage[lang]!.sort { ($0.gender, $0.name) < ($1.gender, $1.name) }
        }
        return byLanguage
    }
}

/// How lively the reading is. Higher temperature and a fresh seed per sentence give more varied intonation.
enum Delivery: String, CaseIterable {
    case steady, natural, expressive

    var title: String {
        switch self {
        case .steady: return "Steady: same reading every time"
        case .natural: return "Natural: some variation"
        case .expressive: return "Expressive: most lively"
        }
    }

    var temperature: Double {
        switch self {
        case .steady: return 0.3     // the runtime's default
        case .natural: return 0.5
        case .expressive: return 0.75
        }
    }

    var variesSeed: Bool { self != .steady }
}

/// Speaking rate through the model's duration_delta condition (measured: -0.3 ≈ 22% faster, +0.15 ≈ 10% slower).
enum Pace: String, CaseIterable {
    case faster, quick, normal, slower

    var title: String {
        switch self {
        case .faster: return "Faster"
        case .quick: return "A little faster"
        case .normal: return "Normal"
        case .slower: return "Slower"
        }
    }

    var durationDelta: Double {
        switch self {
        case .faster: return -0.3
        case .quick: return -0.15
        case .normal: return 0
        case .slower: return 0.15
        }
    }
}

/// Length of the pauses between headings, paragraphs, list items and table rows.
enum PauseLength: String, CaseIterable {
    case short, normal, long

    var title: String {
        switch self {
        case .short: return "Short"
        case .normal: return "Normal"
        case .long: return "Long"
        }
    }

    var scale: Double {
        switch self {
        case .short: return 0.6
        case .normal: return 1
        case .long: return 1.5
        }
    }
}

extension TableStyle {
    var title: String {
        switch self {
        case .withHeaders: return "With column names: “Ana: Age 31, City Lisbon”"
        case .rowByRow: return "Row by row: “Ana, 31, Lisbon”"
        case .skip: return "Skip tables"
        }
    }
}

/// Voice per language, delivery, pace and reading style. Persisted in UserDefaults.
@MainActor
final class VoiceSettings: ObservableObject {
    let catalog: [String: [Voice]]
    let catalogDirectory: URL?

    @Published private(set) var voiceIDByLanguage: [String: String]
    @Published var delivery: Delivery { didSet { defaults.set(delivery.rawValue, forKey: "delivery") } }
    @Published var pace: Pace { didSet { defaults.set(pace.rawValue, forKey: "pace") } }
    @Published var tableStyle: TableStyle { didSet { defaults.set(tableStyle.rawValue, forKey: "tableStyle") } }
    @Published var pauseLength: PauseLength { didSet { defaults.set(pauseLength.rawValue, forKey: "pauseLength") } }

    private let defaults = UserDefaults.standard

    init() {
        catalog = VoiceCatalog.load()
        catalogDirectory = VoiceCatalog.directory()
        voiceIDByLanguage = defaults.dictionary(forKey: "voiceByLanguage") as? [String: String] ?? [:]
        delivery = Delivery(rawValue: defaults.string(forKey: "delivery") ?? "") ?? .natural
        pace = Pace(rawValue: defaults.string(forKey: "pace") ?? "") ?? .normal
        tableStyle = TableStyle(rawValue: defaults.string(forKey: "tableStyle") ?? "") ?? .withHeaders
        pauseLength = PauseLength(rawValue: defaults.string(forKey: "pauseLength") ?? "") ?? .normal
    }

    func readingOptions(mode: FilterMode, language: String) -> ReadingOptions {
        ReadingOptions(mode: mode, tableStyle: tableStyle, pauseScale: pauseLength.scale, language: language)
    }

    /// Built-in first, then the catalog voices for that language.
    func voices(for language: String) -> [Voice] {
        [Voice.builtIn(language: language)] + (catalog[language] ?? [])
    }

    /// The chosen voice. Default: built-in for English (the model's own voice is English),
    /// otherwise the first catalog voice of that language so the accent matches.
    func voice(for language: String) -> Voice {
        let all = voices(for: language)
        if let id = voiceIDByLanguage[language], let v = all.first(where: { $0.id == id }) { return v }
        if language == "en" { return all[0] }
        return all.count > 1 ? all[1] : all[0]
    }

    func select(_ voice: Voice) {
        voiceIDByLanguage[voice.language] = voice.id
        defaults.set(voiceIDByLanguage, forKey: "voiceByLanguage")
    }

    /// Steps to the previous/next voice of that language and returns it.
    @discardableResult
    func step(_ offset: Int, language: String) -> Voice {
        let all = voices(for: language)
        let current = all.firstIndex(of: voice(for: language)) ?? 0
        let next = all[(current + offset + all.count) % all.count]
        select(next)
        return next
    }

    func sampleText(for voice: Voice) -> String {
        let name = voice.isBuiltIn ? "" : " \(voice.name)"
        switch voice.language {
        case "fr": return "Bonjour, je suis\(name). Voici comment je lis votre texte."
        case "de": return "Hallo, ich bin\(name). So klinge ich, wenn ich Ihren Text vorlese."
        case "es": return "Hola, soy\(name). Así sueno al leer tu texto."
        case "pt": return "Olá, eu sou\(name). É assim que eu leio o seu texto."
        default: return voice.isBuiltIn ? "Hi, this is the built-in voice. This is how I sound reading your text."
                                         : "Hi, I'm\(name). This is how I sound reading your text."
        }
    }

    static let languageNames = ["en": "English", "fr": "French", "de": "German", "es": "Spanish", "pt": "Portuguese"]
}
