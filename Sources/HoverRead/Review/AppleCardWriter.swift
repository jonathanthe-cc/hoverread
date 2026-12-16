import Foundation
import HoverReadCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Cards and grading with Apple's on-device model (Apple Intelligence, macOS 26+). Nothing leaves the Mac.
/// The model answers in the same JSON shape Gemini does, so the same strict parser checks it.
enum AppleCardWriter {
    /// The model's context is about 4,000 tokens: instructions, schema and answer included.
    static let maxPageCharacters = 6_500

    enum Status: Equatable {
        case available
        case unavailable(String)
    }

    static var status: Status {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .unavailable("This Mac can't run Apple Intelligence")
            case .unavailable(.appleIntelligenceNotEnabled): return .unavailable("Turn on Apple Intelligence in System Settings")
            case .unavailable(.modelNotReady): return .unavailable("Apple's model is still downloading")
            case .unavailable: return .unavailable("Apple's model isn't available")
            }
        }
        #endif
        return .unavailable("Needs macOS 26 or later")
    }

    static var isAvailable: Bool { status == .available }

    enum Failure: LocalizedError {
        case unavailable(String)
        case unusable
        var errorDescription: String? {
            switch self {
            case .unavailable(let why): return why
            case .unusable: return "Apple's model didn't write usable cards"
            }
        }
    }

    static func deck(title: String, text: String, focus: String?) async throws -> GeminiReview.Deck {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard case .available = status else { throw Failure.unavailable(statusText) }
            let session = LanguageModelSession(instructions: GeminiReview.cardInstructions(focus: focus))
            let page = "Title: \(title)\n\n" + String(text.prefix(maxPageCharacters))
            let response = try await session.respond(to: page, schema: try deckSchema(),
                                                     options: GenerationOptions(temperature: 0.4))
            guard let json = object(response.content.jsonString), let deck = GeminiReview.deck(from: json) else { throw Failure.unusable }
            return deck
        }
        #endif
        throw Failure.unavailable(statusText)
    }

    static func grade(_ q: ReviewQuestion, answer: String) async throws -> GeminiReview.Grade {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard case .available = status else { throw Failure.unavailable(statusText) }
            let session = LanguageModelSession(instructions: GeminiReview.gradeInstructions)
            let response = try await session.respond(to: GeminiReview.gradePrompt(q, answer: answer), schema: try gradeSchema(),
                                                     options: GenerationOptions(temperature: 0.2))
            guard let json = object(response.content.jsonString), let g = GeminiReview.grade(from: json) else { throw Failure.unusable }
            return g
        }
        #endif
        throw Failure.unavailable(statusText)
    }

    /// Smart skim picks for one batch of numbered blocks, as `{"summary", "picks": [{"block", "why"}]}`.
    static func skimJSON(instructions: String, prompt: String, maxPicks: Int) async throws -> [String: Any] {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard case .available = status else { throw Failure.unavailable(statusText) }
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: prompt, schema: try skimSchema(maxPicks: maxPicks),
                                                     options: GenerationOptions(temperature: 0.2))
            guard let json = object(response.content.jsonString) else { throw Failure.unusable }
            return json
        }
        #endif
        throw Failure.unavailable(statusText)
    }

    private static var statusText: String {
        if case .unavailable(let why) = status { return why }
        return ""
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private static func deckSchema() throws -> GenerationSchema {
        let text = DynamicGenerationSchema(type: String.self)
        let texts = { (min: Int?, max: Int?) in DynamicGenerationSchema(arrayOf: text, minimumElements: min, maximumElements: max) }
        typealias P = DynamicGenerationSchema.Property
        let cloze = DynamicGenerationSchema(name: "Cloze", properties: [
            P(name: "sentence", description: "A key fact with the key term replaced by ____", schema: text),
            P(name: "answer", description: "The missing term, 1 to 3 words", schema: text),
            P(name: "accepted", description: "Other right spellings or synonyms", schema: texts(0, 4)),
            P(name: "quote", description: "The page sentence it comes from, copied exactly", schema: text),
        ])
        let choice = DynamicGenerationSchema(name: "Choice", properties: [
            P(name: "question", schema: text),
            P(name: "options", description: "Four short options, one correct", schema: texts(4, 4)),
            P(name: "answer_index", description: "0-based index of the correct option", schema: DynamicGenerationSchema(type: Int.self)),
            P(name: "explanation", description: "One sentence on why it is right", schema: text),
            P(name: "quote", description: "The page sentence it comes from, copied exactly", schema: text),
        ])
        let explain = DynamicGenerationSchema(name: "Explain", properties: [
            P(name: "question", schema: text),
            P(name: "key_points", schema: texts(3, 5)),
            P(name: "model_answer", schema: text),
        ])
        let deck = DynamicGenerationSchema(name: "Deck", properties: [
            P(name: "summary", description: "Two or three plain sentences on what the page teaches", schema: text),
            P(name: "cloze", schema: DynamicGenerationSchema(arrayOf: cloze, minimumElements: 3, maximumElements: 3)),
            P(name: "choice", schema: DynamicGenerationSchema(arrayOf: choice, minimumElements: 3, maximumElements: 3)),
            P(name: "explain", schema: explain),
        ])
        return try GenerationSchema(root: deck, dependencies: [])
    }

    @available(macOS 26, *)
    private static func skimSchema(maxPicks: Int) throws -> GenerationSchema {
        typealias P = DynamicGenerationSchema.Property
        let pick = DynamicGenerationSchema(name: "Pick", properties: [
            P(name: "block", description: "The block's number", schema: DynamicGenerationSchema(type: Int.self)),
            P(name: "why", description: "A few words on what it gives the reader", schema: DynamicGenerationSchema(type: String.self)),
        ])
        let root = DynamicGenerationSchema(name: "Skim", properties: [
            P(name: "summary", description: "One or two plain sentences on what the page is about",
              schema: DynamicGenerationSchema(type: String.self)),
            P(name: "picks", description: "Most important first",
              schema: DynamicGenerationSchema(arrayOf: pick, minimumElements: 1, maximumElements: max(1, maxPicks))),
        ])
        return try GenerationSchema(root: root, dependencies: [])
    }

    @available(macOS 26, *)
    private static func gradeSchema() throws -> GenerationSchema {
        let text = DynamicGenerationSchema(type: String.self)
        typealias P = DynamicGenerationSchema.Property
        let grade = DynamicGenerationSchema(name: "Grade", properties: [
            P(name: "score", description: "0 to 1", schema: DynamicGenerationSchema(type: Double.self)),
            P(name: "feedback", schema: text),
            P(name: "missed", schema: DynamicGenerationSchema(arrayOf: text)),
        ])
        return try GenerationSchema(root: grade, dependencies: [])
    }
    #endif
}
