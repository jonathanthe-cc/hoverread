import Foundation

/// Ask Gemini about a passage: quick prompts, the streaming request body, and reading the stream.
/// Gemini gets the passage as selected, not smart-filtered: it understands tables and Markdown.
public enum GeminiAsk {
    public enum QuickPrompt: String, CaseIterable, Sendable {
        case explain, summarize, translate, define

        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .explain: return "lightbulb"
            case .summarize: return "text.redaction"
            case .translate: return "character.bubble"
            case .define: return "character.book.closed"
            }
        }

        /// The question sent for this prompt. `language` is the reader's own (e.g. "English").
        public func question(language: String) -> String {
            switch self {
            case .explain: return "Explain this passage in plain words. Say what it means and why it matters."
            case .summarize: return "Summarize this passage in a few short bullet points."
            case .translate:
                return "Translate this passage into \(language). If it is already in \(language), translate it into English instead. Keep its formatting."
            case .define:
                return "Define the key terms in this passage, one short line each. If the passage is a single word or phrase, define it and give one example of its use."
            }
        }
    }

    /// Passages longer than this are cut (with a note), so one request stays fast and cheap.
    public static let maxPassageCharacters = 60_000

    static let system = """
    You help someone who highlighted a passage while reading on their Mac. Answer their question about \
    the passage. Be direct and concise: lead with the answer, use short paragraphs or bullet points, and \
    use Markdown for structure. If the passage doesn't contain what is needed, say so and answer from \
    general knowledge, marking which part that is.
    """

    /// The body for `streamGenerateContent`. `history` holds earlier questions and answers about the same
    /// passage, so follow-ups work; the passage is sent once, with the first question.
    /// For Gemini 3 models, thinking is set to minimal: the first words arrive in about 1 s instead of 5 s
    /// (measured on gemini-3.5-flash-lite). Older models don't take `thinkingLevel`, so it is left out for them.
    public static func request(passage: String, source: String?, history: [NoteExchange], question: String,
                               model: String = GeminiReview.defaultModel) -> Data {
        var text = passage.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > maxPassageCharacters {
            text = String(text.prefix(maxPassageCharacters)) + "\n[… passage cut here: it was longer]"
        }
        let context = "Passage" + (source.map { " (from \($0))" } ?? "") + ":\n\"\"\"\n" + text + "\n\"\"\""
        var contents: [[String: Any]] = []
        let turns = history + [NoteExchange(question: question, answer: "")]
        for (i, turn) in turns.enumerated() {
            let ask = i == 0 ? context + "\n\nQuestion: " + turn.question : turn.question
            contents.append(["role": "user", "parts": [["text": ask]]])
            if i < turns.count - 1 { contents.append(["role": "model", "parts": [["text": turn.answer]]]) }
        }
        var config: [String: Any] = ["temperature": 0.4, "maxOutputTokens": 2048]
        if model.hasPrefix("gemini-3") { config["thinkingConfig"] = ["thinkingLevel": "minimal"] }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": contents,
            "generationConfig": config,
        ]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    /// One event of the server-sent stream (`alt=sse`).
    public enum StreamEvent: Equatable, Sendable {
        case text(String)
        /// Gemini stopped for a reason other than finishing ("SAFETY", "MAX_TOKENS", …).
        case stopped(String)
        case error(String)
    }

    /// Reads one line of the stream. Lines that aren't `data:` events, or carry nothing, give nil.
    public static func parse(sseLine line: String) -> [StreamEvent]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] {
            return [.error(error["message"] as? String ?? "unknown error")]
        }
        var events: [StreamEvent] = []
        if let blocked = (json["promptFeedback"] as? [String: Any])?["blockReason"] as? String {
            events.append(.stopped(blocked))
        }
        for candidate in json["candidates"] as? [[String: Any]] ?? [] {
            let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            // Thought summaries, if a model sends them, aren't part of the answer.
            let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { events.append(.text(text)) }
            if let reason = candidate["finishReason"] as? String, reason != "STOP" { events.append(.stopped(reason)) }
            break // one candidate is asked for
        }
        return events.isEmpty ? nil : events
    }

    /// What to tell the reader when Gemini stopped early.
    public static func describe(stop reason: String) -> String {
        switch reason {
        case "MAX_TOKENS": return "The answer was cut off at the length limit."
        case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII": return "Gemini declined to answer this (safety filter)."
        case "RECITATION": return "Gemini stopped because the answer quoted a source too closely."
        default: return "Gemini stopped early (\(reason.lowercased().replacingOccurrences(of: "_", with: " ")))."
        }
    }
}
