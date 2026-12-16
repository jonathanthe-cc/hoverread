import Foundation

/// Request bodies for Gemini (`generateContent` with a JSON response schema) and strict parsing
/// of what comes back. Anything malformed is dropped; too little left means "use on-device cards".
public enum GeminiReview {
    public static let defaultModel = "gemini-3.5-flash-lite"
    /// Longer pages are cut; the start of a page carries most of what it teaches.
    public static let maxPageCharacters = 24_000

    // MARK: Questions

    public static func questionsRequest(title: String, text: String, focus: String?) -> Data {
        let instructions = """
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
        Write in the language of the page. Keep each card self-contained: no "it" or "this" that needs the page to make sense.
        """
        let page = "Title: \(title)\n\n" + String(text.prefix(maxPageCharacters))
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "cloze": ["type": "ARRAY", "items": object([
                    "sentence": string, "answer": string, "accepted": ["type": "ARRAY", "items": string],
                ], required: ["sentence", "answer"])],
                "choice": ["type": "ARRAY", "items": object([
                    "question": string, "options": ["type": "ARRAY", "items": string],
                    "answer_index": ["type": "INTEGER"], "explanation": string,
                ], required: ["question", "options", "answer_index"])],
                "explain": object([
                    "question": string, "key_points": ["type": "ARRAY", "items": string], "model_answer": string,
                ], required: ["question", "key_points", "model_answer"]),
            ],
            "required": ["cloze", "choice", "explain"],
        ]
        return body(system: instructions, user: page, schema: schema, temperature: 0.4)
    }

    public static func parseQuestions(_ response: Data) -> [ReviewQuestion]? {
        guard let json = responseJSON(response) else { return nil }
        var out: [ReviewQuestion] = []
        for c in json["cloze"] as? [[String: Any]] ?? [] {
            guard let sentence = c["sentence"] as? String, let answer = c["answer"] as? String else { continue }
            let prompt = sentence.replacingOccurrences(of: #"_{3,}"#, with: ReviewQuestion.blank, options: .regularExpression)
            let q = ReviewQuestion(kind: .cloze, prompt: prompt, answer: answer.trimmingCharacters(in: .whitespaces),
                                   accepted: (c["accepted"] as? [String]) ?? [],
                                   explanation: prompt.replacingOccurrences(of: ReviewQuestion.blank, with: answer))
            if q.isValid { out.append(q) }
        }
        for c in json["choice"] as? [[String: Any]] ?? [] {
            guard let question = c["question"] as? String, let options = c["options"] as? [String],
                  let index = (c["answer_index"] as? NSNumber)?.intValue, options.indices.contains(index) else { continue }
            let q = ReviewQuestion(kind: .choice, prompt: question, answer: options[index], options: options,
                                   answerIndex: index, explanation: c["explanation"] as? String ?? "")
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
        return kinds.count == QuestionKind.allCases.count ? out : nil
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
        let instructions = """
        Grade a learner's answer to a review question, kindly and briefly. Judge meaning, not wording: \
        paraphrases and examples count. "score" is from 0 to 1: the share of key points the answer gets right, \
        minus anything it gets wrong. "feedback" is one or two sentences to the learner: what they got right, \
        and the most important thing to add or fix. "missed" lists the key points the answer does not cover, \
        copied from the list.
        """
        let user = """
        Question: \(q.prompt)
        Key points:
        \(q.keyPoints.map { "- " + $0 }.joined(separator: "\n"))
        Model answer: \(q.answer)

        Learner's answer: \(answer)
        """
        let schema: [String: Any] = object([
            "score": ["type": "NUMBER"], "feedback": string, "missed": ["type": "ARRAY", "items": string],
        ], required: ["score", "feedback", "missed"])
        return body(system: instructions, user: user, schema: schema, temperature: 0.2)
    }

    public static func parseGrade(_ response: Data) -> Grade? {
        guard let json = responseJSON(response), let score = (json["score"] as? NSNumber)?.doubleValue,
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
