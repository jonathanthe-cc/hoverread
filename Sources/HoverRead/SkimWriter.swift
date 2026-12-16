import Foundation
import HoverReadCore

/// Who picks a skim's passages. Gemini by default.
enum SkimEngine: String, CaseIterable {
    /// Sends the page text to Google. The default: the best picks, and fast on long pages.
    case gemini
    /// Apple Intelligence when this Mac has it, else HoverRead's own picker. Nothing leaves the Mac.
    case auto
    case apple
    case onDevice

    static let defaultEngine = SkimEngine.gemini

    var title: String {
        switch self {
        case .auto: return "On this Mac: Apple Intelligence if available, else HoverRead's picker"
        case .apple: return "Apple Intelligence (on this Mac)"
        case .gemini: return "Gemini (sends the page text to Google; default)"
        case .onDevice: return "HoverRead's picker, no model (on this Mac)"
        }
    }

    var shortName: String {
        switch self {
        case .auto, .apple: return "Apple Intelligence"
        case .gemini: return "Gemini"
        case .onDevice: return "HoverRead's picker"
        }
    }
}

/// Runs a smart skim: splits the text into blocks, asks the chosen model which are worth reading,
/// and assembles the passages. Falls back to HoverRead's own picker if the model can't answer.
enum SkimWriter {
    struct Outcome {
        var result: Skim.Result
        /// Who actually picked (after any fallback).
        var engine: SkimEngine
        /// Why the chosen model wasn't used, if it wasn't.
        var note: String?
    }

    enum Failure: LocalizedError {
        case tooShort
        var errorDescription: String? { "Too short to skim: read it all instead." }
    }

    /// Prompt size per request for Apple's model (its context is about 4,000 tokens).
    static let appleBatchCharacters = 5_000

    static func skim(title: String?, text: String, length: Skim.Length, engine: SkimEngine) async throws -> Outcome {
        let blocks = Skim.blocks(from: text)
        let words = blocks.filter { $0.kind != .heading && $0.kind != .formula }.reduce(0) { $0 + $1.words }
        guard words >= 120, blocks.count >= 3 else { throw Failure.tooShort }

        let resolved: SkimEngine = engine == .auto ? (AppleCardWriter.isAvailable ? .apple : .onDevice) : engine
        do {
            let picks: Skim.Picks
            switch resolved {
            case .gemini: picks = try await gemini(title: title, blocks: blocks, length: length)
            case .apple, .auto: picks = try await apple(title: title, blocks: blocks, length: length)
            case .onDevice: picks = Skim.heuristicPicks(blocks, title: title, length: length)
            }
            return Outcome(result: Skim.assemble(blocks, picks: picks, length: length), engine: resolved)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let why = "\(resolved.shortName) couldn't skim (\(error.localizedDescription))"
            // Gemini without a key or network: Apple's model on this Mac, if it has one, before the picker.
            if resolved == .gemini, AppleCardWriter.isAvailable,
               let picks = try? await apple(title: title, blocks: blocks, length: length) {
                return Outcome(result: Skim.assemble(blocks, picks: picks, length: length), engine: .apple,
                               note: why + "; Apple Intelligence chose instead.")
            }
            try Task.checkCancellation()
            let picks = Skim.heuristicPicks(blocks, title: title, length: length)
            return Outcome(result: Skim.assemble(blocks, picks: picks, length: length), engine: .onDevice,
                           note: why + "; HoverRead's picker chose instead.")
        }
    }

    private static func gemini(title: String?, blocks: [Skim.Block], length: Skim.Length) async throws -> Skim.Picks {
        let data = try await GeminiClient.generate(Skim.geminiRequest(title: title, blocks: blocks, length: length))
        guard let json = Skim.json(fromGemini: data), let picks = Skim.picks(from: json, blocks: blocks) else {
            throw GeminiError.unreadable
        }
        return picks
    }

    /// Apple's model sees the page in batches; each picks its share of the budget, then one more
    /// call sums up the passages if there was more than one batch.
    private static func apple(title: String?, blocks: [Skim.Block], length: Skim.Length) async throws -> Skim.Picks {
        let whole = Skim.budget(for: blocks, length: length)
        let total = max(1, blocks.filter { $0.kind != .heading && $0.kind != .formula }.reduce(0) { $0 + $1.words })
        let batches = Skim.batches(blocks, maxCharacters: appleBatchCharacters)
        var all = Skim.Picks(blocks: [])
        // Interleave the batches' picks so "most important first" holds across the page.
        var perBatch: [[Int]] = []
        for range in batches {
            try Task.checkCancellation()
            let words = blocks[range].filter { $0.kind != .heading && $0.kind != .formula }.reduce(0) { $0 + $1.words }
            guard words > 0 else { continue }
            let share = Double(words) / Double(total)
            let budget = Skim.Budget(words: max(40, Int(Double(whole.words) * share)),
                                     blocks: max(1, Int((Double(whole.blocks) * share).rounded(.up))))
            let json = try await AppleCardWriter.skimJSON(instructions: Skim.instructions(budget),
                                                          prompt: Skim.prompt(title: title, blocks: blocks, range: range),
                                                          maxPicks: budget.blocks + 2)
            guard let picks = Skim.picks(from: json, blocks: blocks, range: range) else { continue }
            perBatch.append(picks.blocks)
            all.why.merge(picks.why) { a, _ in a }
            if batches.count == 1 { all.summary = picks.summary }
        }
        for rank in 0..<(perBatch.map(\.count).max() ?? 0) {
            for list in perBatch where rank < list.count { all.blocks.append(list[rank]) }
        }
        guard !all.blocks.isEmpty else { throw AppleCardWriter.Failure.unusable }
        if batches.count > 1 {
            let picked = Skim.assemble(blocks, picks: all, length: length)
            let json = try? await AppleCardWriter.skimJSON(
                instructions: "Write \"summary\": one or two plain sentences on what the page is about, from the passages below. "
                    + "Write in the language of the passages. Give \"picks\" as [{\"block\": 0, \"why\": \"\"}].",
                prompt: (title.map { "Title: \($0)\n\n" } ?? "") + String(picked.text.prefix(appleBatchCharacters)),
                maxPicks: 1)
            all.summary = (json?["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return all
    }
}
