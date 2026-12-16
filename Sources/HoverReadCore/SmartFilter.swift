import Foundation

public enum FilterMode: String, CaseIterable, Sendable {
    /// Words and numbers, with pauses (. , ? ! ; :) kept so speech has rhythm.
    case smart
    /// Letters, digits and spaces only.
    case strict
    /// The text exactly as selected.
    case off
}

/// Turns raw selected text into clean, speakable text (PRD §5.4).
///
/// Pipeline: normalize → remove markup → per line: drop rule/separator lines, strip list
/// and heading markers, split table cells → keep only letters and digits (plus pause
/// punctuation in smart mode) → join lines into sentences.
public enum SmartFilter {
    public static func apply(_ input: String, mode: FilterMode = .smart) -> String {
        if mode == .off { return input.trimmingCharacters(in: .whitespacesAndNewlines) }

        let text = stripMarkup(normalize(input))
        var sentences: [String] = []
        var paragraph: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.joined(separator: " ")
            paragraph = []
            let spoken = speakable(joined, mode: mode)
            if !spoken.isEmpty { sentences.append(finish(spoken, mode: mode)) }
        }

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flushParagraph(); continue }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { flushParagraph(); continue }
            if isRuleLine(trimmed) { flushParagraph(); continue }

            let (line, isBlock) = stripLineMarkers(rawLine)
            let cells = splitCells(line)

            if cells.count > 1 {
                // A table row: one sentence, cells separated by pauses.
                flushParagraph()
                let spokenCells = cells.map { trimPauses(speakable($0, mode: mode)) }.filter { !$0.isEmpty }
                guard !spokenCells.isEmpty else { continue }
                let row = spokenCells.joined(separator: mode == .strict ? " " : ", ")
                sentences.append(finish(row, mode: mode))
            } else if isBlock {
                // Headings and list items stand alone.
                flushParagraph()
                paragraph = [line]
                flushParagraph()
            } else {
                // Ordinary text: lines wrap inside a paragraph (common in PDFs).
                if let last = paragraph.last, last.hasSuffix("-"),
                   last.dropLast().last?.isLetter == true,
                   line.trimmingCharacters(in: .whitespaces).first?.isLowercase == true {
                    // Re-join a word hyphenated across lines: "exam-\nple" → "example".
                    paragraph[paragraph.count - 1] = String(last.dropLast()) + line.trimmingCharacters(in: .whitespaces)
                } else {
                    paragraph.append(line)
                }
            }
        }
        flushParagraph()
        return sentences.joined(separator: " ")
    }

    // MARK: - Steps

    static func normalize(_ s: String) -> String {
        var out = s.precomposedStringWithCompatibilityMapping // NFKC: ligatures, full-width forms, "…" → "..."
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        out = String(String.UnicodeScalarView(out.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            switch scalar.value {
            case 0x2028, 0x2029: return "\n"                       // line/paragraph separators
            case 0x09, 0x0A: return scalar                          // keep tab and newline
            default: break
            }
            switch scalar.properties.generalCategory {
            case .control, .format: return nil                      // control and zero-width characters
            default: return scalar
            }
        }))
        return out
    }

    private static let markupRules: [(NSRegularExpression, String)] = [
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),                        // images → alt text
        (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),                          // links → link text
        (#"<https?://[^>]+>"#, " "),                                // autolinks
        (#"</?[A-Za-z][^>\n]*>"#, " "),                             // HTML tags
        (#"(?:https?://|www\.)[^\s)>\]]+"#, " "),                   // bare URLs
        (#"&(?:nbsp|amp|lt|gt|quot|apos|#\d+);"#, " "),             // HTML entities
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func stripMarkup(_ s: String) -> String {
        markupRules.reduce(s) { text, rule in
            rule.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1)
        }
    }

    private static func isBoxDrawing(_ scalar: Unicode.Scalar) -> Bool {
        (0x2500...0x257F).contains(scalar.value)
    }

    /// Lines made only of rule characters: `|---|:--:|`, `+----+`, `=====`, `───┼───`, `***`.
    static func isRuleLine(_ trimmed: String) -> Bool {
        let ruleChars = Set("-=_*~+|:#. ")
        var marks = 0
        for scalar in trimmed.unicodeScalars {
            if isBoxDrawing(scalar) { marks += 1; continue }
            guard ruleChars.contains(Character(scalar)) else { return false }
            if "-=_*~".unicodeScalars.contains(scalar) { marks += 1 }
        }
        return marks >= 3
    }

    private static let listMarker = try! NSRegularExpression(
        pattern: #"^\s*(?:[-*+•‣◦▪●○■□➤►✓✔]|\d{1,3}[.)]|[a-z][.)])\s+"#)
    private static let headingMarker = try! NSRegularExpression(pattern: #"^\s{0,3}#{1,6}\s+"#)
    private static let quoteMarker = try! NSRegularExpression(pattern: #"^\s*(?:>\s*)+"#)

    /// Removes list bullets, numbering, heading and quote markers. Returns whether the line is its own block.
    static func stripLineMarkers(_ line: String) -> (String, Bool) {
        var out = line
        var isBlock = false
        for regex in [headingMarker, listMarker, quoteMarker] {
            let range = NSRange(out.startIndex..., in: out)
            if regex.firstMatch(in: out, range: range) != nil {
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
                if regex !== quoteMarker { isBlock = true }
            }
        }
        return (out, isBlock)
    }

    /// Tab-separated (from the selection reader or ⌘C) or pipe/box-drawing tables.
    static func splitCells(_ line: String) -> [String] {
        if line.contains("\t") {
            return line.components(separatedBy: "\t")
        }
        var l = line
        for bar in ["│", "┃", "║"] { l = l.replacingOccurrences(of: bar, with: "|") }
        let trimmed = l.trimmingCharacters(in: .whitespaces)
        let pipes = trimmed.filter { $0 == "|" }.count
        guard pipes >= 2 || (pipes == 1 && (trimmed.hasPrefix("|") || trimmed.hasSuffix("|"))) else { return [line] }
        var core = Substring(trimmed)
        if core.hasPrefix("|") { core = core.dropFirst() }
        if core.hasSuffix("|") { core = core.dropLast() }
        return core.components(separatedBy: "|")
    }

    /// Keeps letters and digits. Smart mode also keeps pause punctuation and symbols that change a number's meaning.
    static func speakable(_ s: String, mode: FilterMode) -> String {
        let chars = Array(s)
        var out = ""
        out.reserveCapacity(chars.count)
        for i in chars.indices {
            let c = chars[i]
            if c.isLetter || c.isNumber { out.append(c); continue }
            if c.isWhitespace || mode == .strict { out.append(" "); continue }

            let prev: Character = i > 0 ? chars[i - 1] : " "
            let next: Character = i + 1 < chars.count ? chars[i + 1] : " "
            switch c {
            case "'", "’", "ʼ":                                     // don't, l'eau
                out.append(prev.isLetter && next.isLetter ? "'" : " ")
            case ".", ",":
                out.append(c)                                       // 3.14, 1,000, or a pause
            case ":":
                out.append(":")                                     // 10:30 or a pause
            case "?", "!", ";":
                out.append(c)
            case "%":
                out.append(prev.isNumber ? "%" : " ")
            case "$", "€", "£", "¥":
                out.append(next.isNumber ? String(c) : " ")
            case "&":
                out.append(" and ")
            case "–", "—":
                if prev.isNumber && next.isNumber { out.append(" to ") }                 // 1990–2000
                else if prev == " " || next == " " { out.append(", ") }                // a pause — like this
                else { out.append(" ") }
            default:
                out.append(" ")                                     // pipes, bullets, arrows, §, #, *, quotes…
            }
        }
        return tidy(out, mode: mode)
    }

    private static let spaces = try! NSRegularExpression(pattern: #"\s+"#)
    private static let spaceBeforePause = try! NSRegularExpression(pattern: #"\s+([.,?!;:])"#)
    private static let pauseRun = try! NSRegularExpression(pattern: #"[.,?!;:](?:\s*[.,?!;:])+"#)
    private static let pauseBeforeWord = try! NSRegularExpression(pattern: #"([,?!;])(?=[^\s\d])"#)

    private static func replace(_ regex: NSRegularExpression, in s: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    /// Collapses whitespace and runs of punctuation (", ." → ".", "?!" → "?").
    static func tidy(_ s: String, mode: FilterMode) -> String {
        var out = replace(spaces, in: s, with: " ")
        if mode == .smart {
            out = replace(spaceBeforePause, in: out, with: "$1")
            let ns = out as NSString
            var result = ""
            var last = 0
            for m in pauseRun.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let run = ns.substring(with: m.range)
                result += run.contains("?") ? "?" : run.contains("!") ? "!" : run.contains(".") ? "." : String(run.first!)
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            out = replace(pauseBeforeWord, in: result, with: "$1 ")
        }
        out = out.trimmingCharacters(in: .whitespaces)
        // No leading punctuation.
        while let first = out.first, ".,?!;:".contains(first) { out.removeFirst(); out = out.trimmingCharacters(in: .whitespaces) }
        return out
    }

    static func trimPauses(_ s: String) -> String {
        var out = s
        while let last = out.last, ".,;:".contains(last) || last == " " { out.removeLast() }
        return out
    }

    /// Makes a line or row end like a sentence.
    static func finish(_ s: String, mode: FilterMode) -> String {
        guard mode == .smart else { return s }
        var out = s
        while let last = out.last, ",;:".contains(last) || last == " " { out.removeLast() }
        guard let last = out.last else { return out }
        if !".?!".contains(last) { out.append(".") }
        return out
    }
}
