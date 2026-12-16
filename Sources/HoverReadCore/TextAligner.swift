import Foundation

/// Finds where spoken sentences came from in the original text, so the reading marker can
/// point at them. Spoken text is not a copy of the source (symbols filtered, words repaired,
/// "Table, 2 rows" announced), so matching is by words, fuzzy, and only moves forward.
public struct TextAligner {
    struct Token {
        let word: String
        /// UTF-16 offsets in the source, the unit the Accessibility API counts in.
        let range: Range<Int>
    }

    let tokens: [Token]
    private(set) var cursor = 0
    /// How far ahead of the last match to look for the next sentence.
    let window: Int

    /// `window`: words to look ahead for the next sentence. A skim jumps over whole sections, so it
    /// looks through the rest of the text.
    public init(source: String, window: Int = 800) {
        tokens = Self.tokenize(source).map { Token(word: $0.0, range: $0.1) }
        self.window = window
    }

    /// The UTF-16 range in the source that `spoken` was read from, or nil if it isn't there
    /// (an announcement such as "Code block skipped."). A miss doesn't move the cursor.
    public mutating func locate(_ spoken: String) -> Range<Int>? {
        let words = Self.tokenize(spoken).map(\.0)
        guard !words.isEmpty, cursor < tokens.count else { return nil }
        // `window` may be `.max` (look through the rest): add without overflowing.
        let limit = cursor + min(window, tokens.count - cursor)

        // Start: the first leading word found together with the word after it (a bigram),
        // else a leading word found alone, if it is distinctive enough.
        var start: (s: Int, a: Int)?
        outer: for a in 0..<min(words.count - 1, 6) {
            for s in cursor..<min(limit, tokens.count - 1)
            where tokens[s].word == words[a] && tokens[s + 1].word == words[a + 1] {
                start = (s, a); break outer
            }
        }
        if start == nil {
            // Short words ("Bo", "42") only close to the last match, where they're unlikely to be a coincidence.
            outer: for a in 0..<min(words.count, 3) {
                let reach = words[a].count >= 3 ? limit : min(limit, cursor + 40)
                for s in cursor..<reach where tokens[s].word == words[a] { start = (s, a); break outer }
            }
        }
        guard let (s, a) = start else { return nil }

        // End: the trailing word whose match sits closest to where it should be.
        var end = s
        let reach = min(tokens.count, s + (words.count - a) * 2 + 8)
        for b in stride(from: words.count - 1, to: a, by: -1) {
            let expected = s + (b - a)
            var best: (e: Int, score: Int)?
            for e in (s + 1)..<max(s + 1, reach) where tokens[e].word == words[b] {
                let bigram = b > 0 && tokens[e - 1].word == words[b - 1]
                let score = abs(e - expected) - (bigram ? 1000 : 0)
                if best == nil || score < best!.score { best = (e, score) }
            }
            if let best { end = best.e; break }
        }
        cursor = end + 1
        return tokens[s].range.lowerBound..<tokens[end].range.upperBound
    }

    /// Lowercased, accent-folded runs of letters or digits, split where camelCase or
    /// letter–digit runs meet ("wordsLikeThis", "page12"), as the speech repairs do.
    static func tokenize(_ text: String) -> [(String, Range<Int>)] {
        var out: [(String, Range<Int>)] = []
        var current = ""
        var startOffset = 0
        var offset = 0
        var previous: Character?

        func flush() {
            if !current.isEmpty {
                let folded = current.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                out.append((folded, startOffset..<offset))
            }
            current = ""
        }
        for ch in text {
            let width = ch.utf16.count
            if ch.isLetter || ch.isNumber {
                if let p = previous, !current.isEmpty,
                   (p.isLowercase && ch.isUppercase) || (p.isLetter && ch.isNumber) || (p.isNumber && ch.isLetter) {
                    flush()
                }
                if current.isEmpty { startOffset = offset }
                current.append(ch)
            } else {
                flush()
            }
            offset += width
            previous = ch
            if !(ch.isLetter || ch.isNumber) { startOffset = offset }
        }
        flush()
        return out
    }
}
