import Foundation

/// Request bodies for Gemini (`generateContent` with a JSON response schema) and strict parsing
/// of what comes back. Anything malformed is dropped; too little left means "use on-device cards".
public enum GeminiReview {
    public static let defaultModel = "gemini-3.5-flash-lite"
    /// Longer pages are cut; the start of a page carries most of what it teaches.
    public static let maxPageCharacters = 24_000

    // MARK: Questions

    public static func questionsRequest(title: String, text: String, focus: String?) -> Data {
        let page = "Title: \(title)\n\n" + String(text.prefix(maxPageCharacters))
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "cloze": ["type": "ARRAY", "items": object([
                    "sentence": string, "answer": string, "accepted": ["type": "ARRAY", "items": string], "quote": string,
                ], required: ["sentence", "answer"])],
                "choice": ["type": "ARRAY", "items": object([
                    "question": string, "options": ["type": "ARRAY", "items": string],
                    "answer_index": ["type": "INTEGER"], "explanation": string, "quote": string,
                ], required: ["question", "options", "answer_index"])],
                "explain": object([
                    "question": string, "key_points": ["type": "ARRAY", "items": string], "model_answer": string,
                ], required: ["question", "key_points", "model_answer"]),
                "summary": string,
            ],
            "required": ["cloze", "choice", "explain", "summary"],
        ]
        return body(system: cardInstructions(focus: focus), user: page, schema: schema, temperature: 0.4)
    }

    /// What a card writer is asked for (Gemini and Apple's on-device model get the same brief).
    public static func cardInstructions(focus: String?) -> String {
        """
        You write spaced-repetition review cards for someone who read the page below and wants to remember it.
        Test the ideas that matter: key concepts, definitions, how things work and why. Skip trivia such as \
        author names, publication dates, navigation, ads and comments. Every card must be answerable from the page alone.
        Make:
        - 3 fill-in-the-blank cards. "sentence" restates one key fact with the key term replaced by exactly one ____ \
        (four underscores). "answer" is that term, 1 to 3 words. "accepted" lists other spellings or synonyms that are also right.
        - 3 multiple-choice cards with 4 short options each, exactly one correct, and distractors of the same kind that \
        a careless reader could pick. "answer_index" is the 0-based index of the correct option. "explanation" is one \
        sentence on why it is right.
        - 1 "describe in your own words" card about the central concept\(focus.map { " (the section “\($0)”)" } ?? ""): \
        an open question, 3 to 5 "key_points" a good answer covers, and a 2 to 3 sentence "model_answer".
        For every blank and multiple-choice card, "quote" is the one sentence of the page that supports it, copied exactly.
        Also write a "summary": two or three plain sentences on what the page teaches.
        Write in the language of the page. Keep each card self-contained: no "it" or "this" that needs the page to make sense.
        """
    }

    /// Cards and a summary, from Gemini or from Apple's on-device model (same JSON shape).
    public struct Deck: Sendable {
        public var questions: [ReviewQuestion]
        public var summary: String?
    }

    public static func parseQuestions(_ response: Data) -> [ReviewQuestion]? { parseDeck(response)?.questions }

    public static func parseDeck(_ response: Data) -> Deck? {
        guard let json = responseJSON(response) else { return nil }
        return deck(from: json)
    }

    /// Validates a deck in the JSON shape the prompt asks for. Nil unless every kind of card is there.
    public static func deck(from json: [String: Any]) -> Deck? {
        var out: [ReviewQuestion] = []
        for c in json["cloze"] as? [[String: Any]] ?? [] {
            guard let sentence = c["sentence"] as? String, let answer = c["answer"] as? String else { continue }
            let prompt = sentence.replacingOccurrences(of: #"_{3,}"#, with: ReviewQuestion.blank, options: .regularExpression)
            let q = ReviewQuestion(kind: .cloze, prompt: prompt, answer: answer.trimmingCharacters(in: .whitespaces),
                                   accepted: (c["accepted"] as? [String]) ?? [],
                                   explanation: prompt.replacingOccurrences(of: ReviewQuestion.blank, with: answer),
                                   quote: c["quote"] as? String)
            if q.isValid { out.append(q) }
        }
        for c in json["choice"] as? [[String: Any]] ?? [] {
            guard let question = c["question"] as? String, let options = c["options"] as? [String],
                  let index = (c["answer_index"] as? NSNumber)?.intValue, options.indices.contains(index) else { continue }
            let q = ReviewQuestion(kind: .choice, prompt: question, answer: options[index], options: options,
                                   answerIndex: index, explanation: c["explanation"] as? String ?? "", quote: c["quote"] as? String)
            if q.isValid { out.append(q) }
        }
        if let e = json["explain"] as? [String: Any], let question = e["question"] as? String {
            let q = ReviewQuestion(kind: .explain, prompt: question, answer: e["model_answer"] as? String ?? "",
                                   keyPoints: (e["key_points"] as? [String] ?? []).filter { !$0.isEmpty },
                                   explanation: "Compare with the key points.")
            if q.isValid { out.append(q) }
        }
        // A usable deck has at least one of each kind.
        let kinds = Set(out.map(\.kind))
        guard kinds.count == QuestionKind.allCases.count else { return nil }
        let summary = (json["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Deck(questions: out, summary: summary?.isEmpty == false ? summary : nil)
    }

    /// Keeps a card's quote only if it really is on the page (models paraphrase), so links land.
    public static func verifyQuotes(_ questions: [ReviewQuestion], in text: String) -> [ReviewQuestion] {
        let page = " " + AnswerCheck.normalize(text) + " "
        return questions.map { q in
            var q = q
            if let quote = q.quote {
                let n = AnswerCheck.normalize(quote)
                if n.split(separator: " ").count < 4 || !page.contains(" " + n + " ") { q.quote = nil }
            }
            return q
        }
    }

    // MARK: Knowledge graph

    /// What the graph request sends for each lesson: no page text, only these.
    public struct LessonDigest: Sendable {
        public var title: String
        public var summary: String
        public var keyTerms: [String]
        public init(title: String, summary: String, keyTerms: [String]) {
            self.title = title
            self.summary = summary
            self.keyTerms = keyTerms
        }
    }

    public static func graphRequest(_ lessons: [LessonDigest], existingConcepts: [String]) -> Data {
        let instructions = """
        You organise someone's reading into a knowledge graph for Obsidian. From the lessons below, find the \
        concepts they are about: techniques, ideas, tools, people, fields. Aim for 5 to 40 concepts in total, only \
        ones that matter for understanding, and merge synonyms into one name. Prefer names from the existing \
        concept list when they fit, spelled exactly the same. Each concept gets a one-sentence "description", \
        the 0-based indexes of the "lessons" that discuss it, and "related" links to other concepts in your list \
        with a short lowercase "relation" (for example "is a kind of", "uses", "contrasts with", "is part of"). \
        Link lessons through shared concepts so the graph shows how the reading connects.
        """
        var user = "Existing concepts: " + (existingConcepts.isEmpty ? "none" : existingConcepts.joined(separator: "; ")) + "\n\nLessons:\n"
        for (i, l) in lessons.enumerated() {
            user += "[\(i)] \(l.title)\nSummary: \(l.summary)\nKey terms: \(l.keyTerms.joined(separator: ", "))\n\n"
        }
        let schema: [String: Any] = object([
            "concepts": ["type": "ARRAY", "items": object([
                "name": string, "description": string,
                "lessons": ["type": "ARRAY", "items": ["type": "INTEGER"]],
                "related": ["type": "ARRAY", "items": object(["name": string, "relation": string], required: ["name", "relation"])],
            ], required: ["name", "description", "lessons", "related"])],
        ], required: ["concepts"])
        return body(system: instructions, user: user, schema: schema, temperature: 0.3)
    }

    /// Concepts with valid lesson indexes; related links only to concepts that exist; names unique.
    public static func parseGraph(_ response: Data, lessonCount: Int) -> KnowledgeGraph? {
        guard let json = responseJSON(response), let raw = json["concepts"] as? [[String: Any]] else { return nil }
        var concepts: [KnowledgeGraph.Concept] = []
        var seen = Set<String>()
        for c in raw {
            guard let name = (c["name"] as? String).map(ObsidianNote.cleanName), !name.isEmpty,
                  seen.insert(name.lowercased()).inserted else { continue }
            let lessons = ((c["lessons"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
                .filter { (0..<lessonCount).contains($0) }
            let related = ((c["related"] as? [[String: Any]]) ?? []).compactMap { r -> KnowledgeGraph.Link? in
                guard let n = (r["name"] as? String).map(ObsidianNote.cleanName), !n.isEmpty else { return nil }
                return KnowledgeGraph.Link(name: n, relation: (r["relation"] as? String) ?? "relates to")
            }
            concepts.append(.init(name: name, description: c["description"] as? String ?? "",
                                  lessons: Array(Set(lessons)).sorted(), related: related))
        }
        let names = Dictionary(concepts.map { ($0.name.lowercased(), $0.name) }, uniquingKeysWith: { a, _ in a })
        for i in concepts.indices {
            concepts[i].related = concepts[i].related.compactMap { link in
                guard let canonical = names[link.name.lowercased()], canonical != concepts[i].name else { return nil }
                return KnowledgeGraph.Link(name: canonical, relation: link.relation)
            }
        }
        concepts = concepts.filter { !$0.lessons.isEmpty || !$0.related.isEmpty }
        return concepts.isEmpty ? nil : KnowledgeGraph(concepts: concepts)
    }

    // MARK: Grading own-words answers

    public struct Grade: Sendable, Equatable {
        public var score: Double
        public var feedback: String
        public var missed: [String]

        public init(score: Double, feedback: String, missed: [String]) {
            self.score = score
            self.feedback = feedback
            self.missed = missed
        }
    }

    /// Only the question, its key points, the model answer and your answer are sent, not the page.
    public static func gradeRequest(_ q: ReviewQuestion, answer: String) -> Data {
        let schema: [String: Any] = object([
            "score": ["type": "NUMBER"], "feedback": string, "missed": ["type": "ARRAY", "items": string],
        ], required: ["score", "feedback", "missed"])
        return body(system: gradeInstructions, user: gradePrompt(q, answer: answer), schema: schema, temperature: 0.2)
    }

    public static let gradeInstructions = """
        Grade a learner's answer to a review question, kindly and briefly. Judge meaning, not wording: \
        paraphrases and examples count. "score" is from 0 to 1: the share of key points the answer gets right, \
        minus anything it gets wrong. "feedback" is one or two sentences to the learner: what they got right, \
        and the most important thing to add or fix. "missed" lists the key points the answer does not cover, \
        copied from the list.
        """

    public static func gradePrompt(_ q: ReviewQuestion, answer: String) -> String {
        """
        Question: \(q.prompt)
        Key points:
        \(q.keyPoints.map { "- " + $0 }.joined(separator: "\n"))
        Model answer: \(q.answer)

        Learner's answer: \(answer)
        """
    }

    public static func parseGrade(_ response: Data) -> Grade? {
        responseJSON(response).flatMap(grade(from:))
    }

    public static func grade(from json: [String: Any]) -> Grade? {
        guard let score = (json["score"] as? NSNumber)?.doubleValue,
              let feedback = json["feedback"] as? String else { return nil }
        return Grade(score: min(max(score, 0), 1), feedback: feedback, missed: json["missed"] as? [String] ?? [])
    }

    // MARK: Plumbing

    private static let string: [String: Any] = ["type": "STRING"]

    private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
        ["type": "OBJECT", "properties": properties, "required": required]
    }

    private static func body(system: String, user: String, schema: [String: Any], temperature: Double) -> Data {
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": user]]]],
            "generationConfig": [
                "responseMimeType": "application/json",
                "responseSchema": schema,
                "temperature": temperature,
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// The JSON object in the first candidate's text.
    static func responseJSON(_ data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { return nil }
        let text = parts.compactMap { $0["text"] as? String }.joined()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
        return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
    }
}
