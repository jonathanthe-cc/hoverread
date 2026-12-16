import Foundation

/// Text the voice can't say well, found so the reading plan can skip it with a short note, the
/// way it skips code blocks: formulas (LaTeX, Unicode math, web MathML) and Chinese, Japanese
/// or Korean text (the voice speaks English, French, German, Spanish and Portuguese only).
public enum NonSpeech {
    // MARK: Formulas

    /// Put in place of an inline formula (by the article reader, and for `$…$` LaTeX); the
    /// planner says a short word for it ("formula") instead of reading the symbols.
    public static let inlineFormula = "⟦formula⟧"

    /// A line standing for a displayed formula (the article reader writes it for web maths).
    public static let displayFormula = "⟦display formula⟧"

    /// Marks formulas in raw text before it is normalized: whole formula lines become
    /// `displayFormula`, inline `$…$` maths becomes `inlineFormula`. `$$` blocks are left for the planner.
    /// Table rows and headings are left alone.
    public static func markFormulas(_ text: String) -> String {
        guard text.contains(where: { $0 == "$" || $0 == "\\" || $0 == "=" || mathSymbols.contains($0) || isMathLetter($0) || isSubOrSuperscript($0) })
        else { return text }
        var inFence = false, inMath = false
        return text.components(separatedBy: "\n").map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inFence.toggle(); return line }
            if inFence || t.hasPrefix("#") || t.contains("|") || t.contains("\t") { return line }
            // Display-maths fences are the planner's: it skips everything up to their end.
            if inMath { if t.hasSuffix("$$") || t.hasPrefix("\\]") || t.hasPrefix("\\end{") { inMath = false }; return line }
            if t.hasPrefix("$$") || t.hasPrefix("\\[") || t.hasPrefix("\\begin{") {
                let oneLine = (t.hasPrefix("$$") && t.count > 4 && t.hasSuffix("$$")) || (t.hasPrefix("\\[") && t.hasSuffix("\\]"))
                    || (t.hasPrefix("\\begin{") && t.contains("\\end{"))
                inMath = !oneLine
                return line
            }
            let body = t.replacingOccurrences(of: #"^(?:[-*+•]|\d{1,3}[.)])\s+"#, with: "", options: .regularExpression)
            if isFormulaLine(body) { return displayFormula }
            return markInlineLatex(line)
        }.joined(separator: "\n")
    }

    /// Characters that only appear in mathematics.
    static let mathSymbols: Set<Character> = Set("∑∏∐∫∬∭∮√∛∂∇∞≈≅≡≠≤≥≪≫±∓×÷⋅∘∈∉∋⊂⊃⊆⊇∪∩∧∨¬∀∃∄⇒⇐⇔→←↔↦⟹⟺ℝℕℤℚℂ∅⊕⊗⊥∥∝∠′″‴")
    /// Function names that are words but count as maths.
    static let mathWords: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "log", "ln", "exp", "lim", "max", "min",
                                         "sup", "inf", "det", "arg", "mod", "gcd", "lcm", "var", "cov", "sqrt", "frac", "sum",
                                         "prod", "int", "dx", "dy", "dt", "and", "for", "if", "where"]

    /// Whether a whole line is a formula: a display-math line from a PDF or a plain-text page,
    /// such as "f(x) = ∑ᵢ wᵢ xᵢ + b" or "\\frac{a}{b} = c". Prose that mentions a symbol isn't.
    public static func isFormulaLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, t.count <= 300 else { return false }
        let latex = t.range(of: #"\\(frac|sum|int|sqrt|alpha|beta|gamma|delta|theta|lambda|mu|sigma|pi|cdot|times|leq|geq|neq|infty|partial|nabla|mathbb|mathrm|left|right|begin)\b|[\^_]\{"#,
                            options: .regularExpression) != nil
        // Two signs of maths at least, so "→ Next" or "× Close" stay text.
        let symbols = t.filter { mathSymbols.contains($0) || isMathLetter($0) }.count
        let signals = symbols + (t.contains("=") || t.contains("<") || t.contains(">") ? 1 : 0)
            + (t.contains(where: isSubOrSuperscript) ? 1 : 0)
            + (t.range(of: #"[\w)]\s*[+*/^−]\s*[\w(]"#, options: .regularExpression) != nil ? 1 : 0)
        guard latex || signals >= 2 else { return false }
        // Real words (3+ letters, not maths names) mean prose around a symbol.
        let words = t.split { !$0.isLetter }.filter { $0.count >= 3 && !mathWords.contains($0.lowercased()) }
        return words.count <= 2 || (latex && words.count <= 4)
    }

    /// Greek letters and mathematical alphanumerics (𝑥, 𝐀), which PDFs use for variables.
    static func isMathLetter(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x391...0x3C9).contains(v) || (0x1D400...0x1D7FF).contains(v)
    }

    static func isSubOrSuperscript(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x2070...0x209F).contains(v) || [0xB2, 0xB3, 0xB9].contains(v)
    }

    /// `$…$` and `\(…\)` in a line become `inlineFormula`, unless the maths is a single plain
    /// token ("$n$" → "n"), which reads fine.
    public static func markInlineLatex(_ line: String) -> String {
        guard line.contains("$") || line.contains("\\(") else { return line }
        var out = line
        // Pandoc's rule: no space just inside the dollars and no digit right after, so "$5 and $10" stays money.
        for pattern in [#"(?<![\\$\w])\$(?![\s$])([^$\n]{1,200}?)(?<!\s)\$(?![\d$])"#, #"\\\((.{1,200}?)\\\)"#] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = out as NSString
            var result = ""
            var last = 0
            for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let simple = inner.range(of: #"^[A-Za-z0-9]{1,3}$"#, options: .regularExpression) != nil
                result += simple ? inner : inlineFormula
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            out = result
        }
        return out
    }

    // MARK: Chinese, Japanese, Korean

    public enum CJK: String, Sendable { case chinese, japanese, korean }

    static func isHan(_ v: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x20000...0x2EBEF).contains(v) || (0xF900...0xFAFF).contains(v)
    }
    static func isKana(_ v: UInt32) -> Bool { (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) || (0xFF66...0xFF9D).contains(v) }
    static func isHangul(_ v: UInt32) -> Bool { (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) }

    public static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return isHan(v) || isKana(v) || isHangul(v)
    }

    /// The share of `text`'s letters that are CJK, and which language they look like.
    public static func cjk(in text: String) -> (share: Double, language: CJK?) {
        var han = 0, kana = 0, hangul = 0, letters = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isHan(v) { han += 1 } else if isKana(v) { kana += 1 } else if isHangul(v) { hangul += 1 }
            else if CharacterSet.letters.contains(scalar) { letters += 1; continue } else { continue }
            // A CJK character carries about a word, where Latin letters take ~5 per word.
            letters += 5
        }
        let cjk = han + kana + hangul
        guard cjk > 0, letters > 0 else { return (0, nil) }
        let language: CJK = hangul > han + kana ? .korean : (kana > 0 ? .japanese : .chinese)
        return (Double(cjk * 5) / Double(letters), language)
    }

    /// Removes CJK runs (and the CJK punctuation around them) from mostly-Latin text, so a word
    /// such as 東京 in an English sentence isn't handed to the voice.
    public static func stripCJK(_ text: String) -> String {
        var out = ""
        var dropped = false
        for c in text {
            if isCJK(c) || (dropped && "、。，！？：；「」『』（）【】・〜ー".contains(c)) {
                dropped = true
                continue
            }
            if dropped, !c.isWhitespace, out.last.map({ !$0.isWhitespace }) == true { out.append(" ") }
            dropped = false
            out.append(c)
        }
        return out.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
    }

    /// Text is skipped as CJK when at least this share of it is.
    public static let cjkSkipShare = 0.4
}
