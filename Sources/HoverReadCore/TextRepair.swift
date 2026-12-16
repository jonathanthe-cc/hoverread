import Foundation

/// Repairs text that copies badly out of PDFs and web pages, so words are spoken apart and
/// nothing meaningless is read aloud. Runs on one line (or one table cell) at a time.
public enum TextRepair {
    private static func rx(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static let rules: [(NSRegularExpression, String)] = [
        // Citation markers: "fast[12]", "fast [3, 4]", "fast[5–7]" → "fast"
        (rx(#"\s?\[\d+(?:\s*[,–-]\s*\d+)*\]"#), ""),
        // Missing space after a sentence end: "end.Next" → "end. Next"
        (rx(#"([a-z\)\]"'’])([.!?])([A-Z])"#), "$1$2 $3"),
        // Missing space after a comma, semicolon or colon between words: "a,b" → "a, b" (not "1,000" or "10:30")
        (rx(#"([A-Za-z\)])([,;:])([A-Za-z])"#), "$1$2 $3"),
        // Words glued at a case change: "wordsJoined" → "words Joined" (leaves "iPhone", "macOS")
        (rx(#"([a-z]{3,})([A-Z][a-z]{2,})"#), "$1 $2"),
        // Words glued to numbers: "page12" → "page 12", "12pages" → "12 pages" (leaves "40M", "5km", "3rd", "mp3")
        (rx(#"([A-Za-z]{3,})(\d)"#), "$1 $2"),
        (rx(#"(\d)([A-Za-z]{3,})"#), "$1 $2"),
    ]

    public static func fix(_ line: String) -> String {
        var s = rules.reduce(line) { text, rule in
            rule.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1)
        }
        s = calmCapitals(s)
        return s
    }

    /// "PAGE 1 HEADING" → "Page 1 heading": shouted lines read better in sentence case.
    /// Only for lines that are mostly capitals; short acronyms (USA, API) stay as they are.
    static func calmCapitals(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        guard letters.count >= 6 else { return s }
        let upper = letters.filter(\.isUppercase).count
        guard Double(upper) / Double(letters.count) > 0.8 else { return s }

        var out = ""
        var word = ""
        var first = true
        func flush() {
            guard !word.isEmpty else { return }
            if word.count >= 4, word.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
                let lower = word.lowercased()
                out += first ? lower.prefix(1).uppercased() + lower.dropFirst() : lower
            } else {
                out += word
            }
            if word.contains(where: \.isLetter) || word.contains(where: \.isNumber) { first = false }
            word = ""
        }
        for ch in s {
            if ch.isLetter || ch.isNumber || ch == "'" { word.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }
}
