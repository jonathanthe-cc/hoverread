import Foundation

/// Lenient answer checking, so a typo or a plural doesn't count as wrong.
public enum AnswerCheck {
    /// Lowercased, accents folded, punctuation dropped, leading article dropped, spaces collapsed.
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words: [String] = []
        var current = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber { current.append(ch) } else if !current.isEmpty { words.append(current); current = "" }
        }
        if !current.isEmpty { words.append(current) }
        if words.count > 1, ["the", "a", "an"].contains(words[0]) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// Whether a typed blank matches the answer or one of the accepted alternatives.
    public static func matches(_ given: String, answer: String, accepted: [String] = []) -> Bool {
        let g = normalize(given)
        guard !g.isEmpty else { return false }
        return ([answer] + accepted).contains { close(g, normalize($0)) }
    }

    private static func close(_ a: String, _ b: String) -> Bool {
        if a == b || singular(a) == singular(b) { return true }
        // Numbers must be exact: 1998 is not 1999.
        if a.contains(where: \.isNumber) || b.contains(where: \.isNumber) { return a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") }
        let allowed = b.count >= 9 ? 2 : b.count >= 5 ? 1 : 0
        return allowed > 0 && distance(a, b, limit: allowed) <= allowed
    }

    private static func singular(_ s: String) -> String {
        s.split(separator: " ").map { w -> String in
            if w.count > 4, w.hasSuffix("ies") { return w.dropLast(3) + "y" }
            if w.count > 3, w.hasSuffix("es"), ["s", "x", "z", "h"].contains(w.dropLast(2).last.map(String.init) ?? "") { return String(w.dropLast(2)) }
            if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { return String(w.dropLast()) }
            return String(w)
        }.joined(separator: " ")
    }

    /// Levenshtein distance, giving up once it exceeds `limit`.
    static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > limit { return limit + 1 }
        var prev = Array(0...y.count)
        for i in 1...max(x.count, 1) where !x.isEmpty {
            var row = [i] + Array(repeating: 0, count: y.count)
            for j in 1...max(y.count, 1) where !y.isEmpty {
                row[j] = min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            if row.min()! > limit { return limit + 1 }
            prev = row
        }
        return prev[y.count]
    }

    // MARK: - Own-words answers, on device

    /// How much of each key point an own-words answer touches, by shared content words.
    /// A rough check for when Gemini isn't used; the card also shows the model answer.
    public static func coverage(of answer: String, keyPoints: [String]) -> (score: Double, missed: [String]) {
        let said = Set(contentWords(answer))
        guard !keyPoints.isEmpty else { return (0, []) }
        var covered = 0.0
        var missed: [String] = []
        for point in keyPoints {
            let words = Set(contentWords(point))
            guard !words.isEmpty else { covered += 1; continue }
            let hit = Double(words.filter(said.contains).count) / Double(words.count)
            if hit >= 0.34 { covered += 1 } else if hit >= 0.15 { covered += 0.5; missed.append(point) } else { missed.append(point) }
        }
        return (covered / Double(keyPoints.count), missed)
    }

    /// Content words, cut to a 5-letter stem so "layouts" meets "layout" and "arranging" meets "arranges".
    static func contentWords(_ s: String) -> [String] {
        normalize(s).split(separator: " ").compactMap { w in
            guard w.count >= 4 || w.contains(where: \.isNumber), !Words.common.contains(String(w)) else { return nil }
            return String(w.prefix(5))
        }
    }
}

/// Very common words, which say little about what a sentence is about.
enum Words {
    static let common: Set<String> = [
        "the", "a", "an", "and", "or", "but", "if", "then", "else", "of", "to", "in", "on", "at", "by", "for", "with",
        "from", "into", "onto", "over", "under", "about", "as", "is", "are", "was", "were", "be", "been", "being", "am",
        "it", "its", "this", "that", "these", "those", "there", "here", "which", "who", "whom", "whose", "what", "when",
        "where", "why", "how", "all", "any", "both", "each", "few", "more", "most", "other", "some", "such", "no", "nor",
        "not", "only", "own", "same", "so", "than", "too", "very", "can", "will", "just", "should", "would", "could",
        "may", "might", "must", "shall", "do", "does", "did", "doing", "done", "have", "has", "had", "having", "you",
        "your", "yours", "we", "our", "ours", "they", "them", "their", "theirs", "he", "she", "him", "her", "his",
        "i", "me", "my", "mine", "also", "like", "use", "used", "uses", "using", "make", "makes", "made", "get", "gets",
        "one", "two", "first", "new", "way", "ways", "thing", "things", "lot", "lots", "many", "much", "well", "even",
        "still", "because", "while", "though", "although", "however", "therefore", "thus", "since", "until", "unless",
        "between", "through", "during", "before", "after", "above", "below", "again", "further", "once", "out", "up",
        "down", "off", "now", "see", "need", "needs", "want", "wants", "let", "lets", "set", "sets", "take", "takes",
        "give", "gives", "example", "examples", "following", "page", "article", "section", "note",
        "something", "anything", "everything", "nothing", "someone", "anyone", "everyone", "often", "usually",
        "really", "simply", "basically", "actually", "within", "without", "across", "along", "around", "among",
        "able", "every", "either", "neither", "whether", "yet", "different", "another", "next", "last",
        "time", "times", "work", "works", "part", "parts", "kind", "kinds", "case", "cases", "number", "value",
        "values", "default", "result", "results", "good", "great", "best", "better", "right", "left", "true", "false",
        "said", "says", "say", "know", "think", "look", "looks", "go", "goes", "going", "come", "comes", "put",
        "keep", "keeps", "show", "shows", "allow", "allows", "provide", "provides", "called", "call", "calls",
    ]
}
