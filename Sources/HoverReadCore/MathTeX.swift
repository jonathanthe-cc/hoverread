import Foundation

/// Formulas as LaTeX, so notes keep them and Markdown apps (Obsidian, Typora, GitHub) render
/// them: `$…$` inside a sentence, `$$ … $$` on their own lines. The voice skips them either way.
public enum MathTeX {
    // MARK: Unicode → LaTeX

    static let symbols: [Character: String] = [
        "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta", "ε": "\\epsilon", "ζ": "\\zeta", "η": "\\eta",
        "θ": "\\theta", "ι": "\\iota", "κ": "\\kappa", "λ": "\\lambda", "μ": "\\mu", "ν": "\\nu", "ξ": "\\xi", "π": "\\pi",
        "ρ": "\\rho", "σ": "\\sigma", "τ": "\\tau", "υ": "\\upsilon", "φ": "\\phi", "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega",
        "Γ": "\\Gamma", "Δ": "\\Delta", "Θ": "\\Theta", "Λ": "\\Lambda", "Ξ": "\\Xi", "Π": "\\Pi", "Σ": "\\Sigma",
        "Φ": "\\Phi", "Ψ": "\\Psi", "Ω": "\\Omega", "ϕ": "\\varphi", "ϵ": "\\varepsilon",
        "∑": "\\sum", "∏": "\\prod", "∫": "\\int", "∬": "\\iint", "∮": "\\oint", "√": "\\sqrt", "∂": "\\partial",
        "∇": "\\nabla", "∞": "\\infty", "≈": "\\approx", "≅": "\\cong", "≡": "\\equiv", "≠": "\\neq", "≤": "\\leq",
        "≥": "\\geq", "≪": "\\ll", "≫": "\\gg", "±": "\\pm", "∓": "\\mp", "×": "\\times", "÷": "\\div", "⋅": "\\cdot",
        "·": "\\cdot", "∘": "\\circ", "∈": "\\in", "∉": "\\notin", "∋": "\\ni", "⊂": "\\subset", "⊃": "\\supset",
        "⊆": "\\subseteq", "⊇": "\\supseteq", "∪": "\\cup", "∩": "\\cap", "∧": "\\land", "∨": "\\lor", "¬": "\\neg",
        "∀": "\\forall", "∃": "\\exists", "⇒": "\\Rightarrow", "⇐": "\\Leftarrow", "⇔": "\\Leftrightarrow",
        "→": "\\to", "←": "\\leftarrow", "↔": "\\leftrightarrow", "↦": "\\mapsto", "⟹": "\\implies", "⟺": "\\iff",
        "ℝ": "\\mathbb{R}", "ℕ": "\\mathbb{N}", "ℤ": "\\mathbb{Z}", "ℚ": "\\mathbb{Q}", "ℂ": "\\mathbb{C}",
        "∅": "\\emptyset", "⊕": "\\oplus", "⊗": "\\otimes", "⊥": "\\perp", "∥": "\\parallel", "∝": "\\propto",
        "∠": "\\angle", "′": "'", "″": "''", "−": "-", "…": "\\ldots", "⋯": "\\cdots", "ℓ": "\\ell", "ħ": "\\hbar",
        "⟨": "\\langle", "⟩": "\\rangle", "⌊": "\\lfloor", "⌋": "\\rfloor", "⌈": "\\lceil", "⌉": "\\rceil",
    ]

    static let superscripts: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
        "⁺": "+", "⁻": "-", "⁼": "=", "⁽": "(", "⁾": ")", "ⁿ": "n", "ⁱ": "i", "ᵀ": "T",
    ]
    static let subscripts: [Character: Character] = [
        "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
        "₊": "+", "₋": "-", "₌": "=", "₍": "(", "₎": ")", "ₐ": "a", "ₑ": "e", "ₒ": "o", "ₓ": "x", "ₕ": "h", "ₖ": "k",
        "ₗ": "l", "ₘ": "m", "ₙ": "n", "ₚ": "p", "ₛ": "s", "ₜ": "t", "ᵢ": "i", "ⱼ": "j", "ᵣ": "r", "ᵤ": "u", "ᵥ": "v",
    ]

    /// "x² + ∑ᵢ αᵢ ≤ 𝑦" → "x^{2} + \sum_{i} \alpha_{i} \leq y".
    public static func fromUnicode(_ text: String) -> String {
        var out = ""
        var sup = "", sub = ""
        func flushScripts() {
            if !sub.isEmpty { out += "_{\(sub)}"; sub = "" }
            if !sup.isEmpty { out += "^{\(sup)}"; sup = "" }
        }
        for c in text {
            if let s = superscripts[c] { sup.append(s); continue }
            if let s = subscripts[c] { sub.append(s); continue }
            flushScripts()
            if let command = symbols[c] {
                out += command
                // A space after a command that a letter would run into ("\alpha x", not "\alphax").
                if command.last?.isLetter == true { out += " " }
                continue
            }
            // Mathematical italic/bold letters (𝑥, 𝐀) fold to plain ones.
            if NonSpeech.isMathLetter(c), let folded = String(c).precomposedStringWithCompatibilityMapping.first,
               folded != c, symbols[folded] == nil {
                out.append(folded)
                continue
            }
            out.append(c)
        }
        flushScripts()
        return out.replacingOccurrences(of: #"(\\[A-Za-z]+) ([\s^_{}()\[\],.=+\-])"#, with: "$1$2", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: Web pages

    /// LaTeX for a maths element of a web page: the TeX the page carries (Wikipedia's
    /// `{\displaystyle …}`, a TeX annotation), else built from the MathML structure WebKit and
    /// Chromium expose (fractions, roots, sub- and superscripts), else its text.
    public static func latex(from node: WebNode) -> String {
        if let tex = carriedTeX(node) { return tex }
        let built = build(node).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return built.trimmingCharacters(in: .whitespaces)
    }

    static func carriedTeX(_ node: WebNode) -> String? {
        var found: String?
        func visit(_ n: WebNode) {
            guard found == nil else { return }
            for s in [n.label, n.title, n.role == "AXStaticText" ? n.value : ""] where s.contains("\\") {
                if let r = s.range(of: #"^\{\\(?:display|text)style\s*(.*)\}$"#, options: .regularExpression) {
                    found = String(s[r]).replacingOccurrences(of: #"^\{\\(?:display|text)style\s*|\}$"#, with: "", options: .regularExpression)
                    return
                }
                // A TeX annotation (KaTeX, MathJax): backslash commands or braces, no prose.
                if s.range(of: #"\\[A-Za-z]+|[\^_]\{"#, options: .regularExpression) != nil, s.split(separator: " ").count < 80 {
                    found = s
                    return
                }
            }
            n.children.forEach(visit)
        }
        visit(node)
        return found?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func build(_ n: WebNode) -> String {
        let kids = n.children.filter { $0.role != "AXImage" }
        let parts = kids.map(build)
        func group(_ s: String) -> String { s.count == 1 ? s : "{\(s)}" }
        switch n.subrole {
        case "AXMathFraction" where parts.count == 2:
            return "\\frac{\(parts[0])}{\(parts[1])}"
        case "AXMathSquareRoot":
            return "\\sqrt{\(parts.joined())}"
        case "AXMathRoot" where parts.count == 2:
            return "\\sqrt[\(parts[1])]{\(parts[0])}"
        case "AXMathSubscriptSuperscript", "AXMathUnderOver", "AXMathSuperscript", "AXMathSubscript":
            if parts.count >= 3 { return "\(parts[0])_\(group(parts[1]))^\(group(parts[2]))" }
            if parts.count == 2 {
                // A superscript sits higher than its base, a subscript (or an under-script) lower.
                let isSuper: Bool
                if let b = kids[0].frame, let s = kids[1].frame { isSuper = s.midY < b.midY }
                else { isSuper = n.subrole == "AXMathSuperscript" || n.subrole == "AXMathSubscriptSuperscript" }
                return "\(parts[0])\(isSuper ? "^" : "_")\(group(parts[1]))"
            }
        case "AXMathTable":
            return "\\begin{matrix}" + parts.joined(separator: " \\\\ ") + "\\end{matrix}"
        case "AXMathTableRow":
            return parts.joined(separator: " & ")
        default:
            break
        }
        if n.role == "AXStaticText" { return fromUnicode(n.value) }
        return parts.joined()
    }

    // MARK: Notes

    /// Text made ready for a Markdown note: formula lines (PDFs, plain text) become `$$` blocks
    /// in LaTeX; LaTeX that is already there, and everything else, is kept as it is.
    public static func markdown(_ text: String) -> String {
        var inFence = false, inMath = false
        return text.components(separatedBy: "\n").map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inFence.toggle(); return line }
            if inFence { return line }
            if inMath { if t.hasSuffix("$$") { inMath = false }; return line }
            if t.hasPrefix("$$") { inMath = !(t.count > 4 && t.hasSuffix("$$")); return line }
            if t == NonSpeech.displayFormula { return "" }
            guard !t.hasPrefix("#"), !t.contains("|"), !t.contains("\t"), NonSpeech.isFormulaLine(t) else {
                return line.replacingOccurrences(of: NonSpeech.inlineFormula, with: "")
            }
            let latex = t.contains("\\") ? t : fromUnicode(t)
            return "$$\n\(latex)\n$$"
        }.joined(separator: "\n")
    }
}
