import Foundation

/// One spoken piece of a reading plan, with the silence that follows it.
public struct SpeechSegment: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case heading, paragraph, listItem, tableIntro, tableRow, note
    }

    public var kind: Kind
    public var text: String
    /// Seconds of silence after this segment.
    public var pauseAfter: Double

    public init(kind: Kind, text: String, pauseAfter: Double) {
        self.kind = kind
        self.text = text
        self.pauseAfter = pauseAfter
    }
}

public enum TableStyle: String, CaseIterable, Sendable {
    /// "Table, 2 rows. Columns: Name, Age, City." then "Ana: Age 31, City Lisbon."
    case withHeaders
    /// "Name, Age, City." "Ana, 31, Lisbon."
    case rowByRow
    /// "Table skipped."
    case skip
}

public struct ReadingOptions: Sendable {
    public var mode: FilterMode
    public var tableStyle: TableStyle
    /// Multiplies every pause: 0.6 short, 1 normal, 1.5 long.
    public var pauseScale: Double
    /// Language of the spoken announcements ("Table, 3 rows").
    public var language: String

    public init(mode: FilterMode = .smart, tableStyle: TableStyle = .withHeaders, pauseScale: Double = 1, language: String = "en") {
        self.mode = mode
        self.tableStyle = tableStyle
        self.pauseScale = pauseScale
        self.language = language
    }
}

/// Turns selected text into a reading plan: headings, paragraphs, list items and tables each
/// get their own wording and the pause a listener needs to hear the structure.
public enum SpeechPlanner {
    /// Base pauses in seconds, before `pauseScale`.
    public static let basePause: [SpeechSegment.Kind: Double] = [
        .heading: 0.65, .paragraph: 0.5, .listItem: 0.3, .tableIntro: 0.4, .tableRow: 0.35, .note: 0.5,
    ]

    public static func plan(_ input: String, options: ReadingOptions = ReadingOptions()) -> [SpeechSegment] {
        let mode = options.mode
        if mode == .off {
            let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? [] : [SpeechSegment(kind: .paragraph, text: t, pauseAfter: 0)]
        }

        let words = Announcements(language: options.language, strict: mode == .strict)
        // Formulas are found before normalizing, which folds ², 𝑥 and the like into plain letters.
        let text = SmartFilter.stripMarkup(SmartFilter.normalize(NonSpeech.markFormulas(input)))
        var segments: [SpeechSegment] = []
        var paragraph: [String] = []
        var table: [[String]] = []
        var headerMarked = false
        var inFence = false
        /// Inside `$$ … $$`, `\[ … \]` or `\begin{…} … \end{…}`.
        var inMath = false

        func note(_ text: String) {
            segments.append(SpeechSegment(kind: .note, text: text, pauseAfter: basePause[.note]!))
        }

        func emit(_ kind: SpeechSegment.Kind, _ raw: String) {
            // Chinese, Japanese or Korean: skipped when it's most of the text, else left out of it.
            var raw = raw
            let cjk = NonSpeech.cjk(in: raw)
            if cjk.share >= NonSpeech.cjkSkipShare, let language = cjk.language { note(words.cjkSkipped(language)); return }
            if cjk.share > 0 { raw = NonSpeech.stripCJK(raw) }
            let spoken = SmartFilter.speakable(TextRepair.fix(raw), mode: mode)
            guard !spoken.isEmpty else { return }
            segments.append(SpeechSegment(kind: kind, text: SmartFilter.finish(spoken, mode: mode), pauseAfter: basePause[kind]!))
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let lines = paragraph
            paragraph = []
            let joined = lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            // A lone short line with no closing punctuation is a heading ("Introduction", "PAGE 1 HEADING").
            let short = joined.split(separator: " ").count <= 8
            let open = !(joined.last.map { ".?!:;,".contains($0) } ?? false)
            let looksLikeHeading = lines.count == 1 && ((short && open) || isAllCaps(joined))
            emit(looksLikeHeading ? .heading : .paragraph, joined)
        }

        func flushTable() {
            guard !table.isEmpty else { return }
            segments += tableSegments(table, headerMarked: headerMarked, options: options, words: words)
            table = []
            headerMarked = false
        }

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph(); flushTable()
                if !inFence { segments.append(SpeechSegment(kind: .note, text: words.codeSkipped, pauseAfter: basePause[.note]!)) }
                inFence.toggle()
                continue
            }
            if inFence { continue }
            // Display maths: announced once, not read.
            if inMath {
                if trimmed.hasSuffix("$$") || trimmed.hasPrefix("\\]") || trimmed.hasPrefix("\\end{") { inMath = false }
                continue
            }
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") || trimmed.hasPrefix("\\begin{") {
                flushParagraph(); flushTable()
                note(words.formulaSkipped)
                let oneLine = (trimmed.hasPrefix("$$") && trimmed.count > 4 && trimmed.hasSuffix("$$"))
                    || (trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]"))
                    || (trimmed.hasPrefix("\\begin{") && trimmed.contains("\\end{"))
                if !oneLine { inMath = true }
                continue
            }
            if trimmed.isEmpty { flushParagraph(); flushTable(); continue }
            if SmartFilter.isRuleLine(trimmed) {
                flushParagraph()
                if table.count == 1 { headerMarked = true } // |---| or ├──┼──┤ under the first row
                continue
            }

            let (marked, marker) = SmartFilter.stripLineMarkers(rawLine)
            // Inline maths ($…$, or a formula the article reader found) becomes a short word.
            let line = marked.replacingOccurrences(of: NonSpeech.inlineFormula, with: words.formulaWord)
            let cells = SmartFilter.splitCells(line)
            if cells.count > 1 {
                flushParagraph()
                table.append(cells.map { NonSpeech.stripCJK($0) })
                continue
            }
            flushTable()
            // A line that is a formula (PDFs, plain text, web maths): announced, not read.
            if line.trimmingCharacters(in: .whitespaces) == NonSpeech.displayFormula {
                flushParagraph()
                note(words.formulaSkipped)
                continue
            }
            switch marker {
            case .heading:
                flushParagraph(); emit(.heading, line)
            case .listItem:
                flushParagraph(); emit(.listItem, line)
            case .quote, .none:
                // Lines wrap inside a paragraph (common in PDFs).
                if let last = paragraph.last, last.hasSuffix("-"), last.dropLast().last?.isLetter == true,
                   line.trimmingCharacters(in: .whitespaces).first?.isLowercase == true {
                    paragraph[paragraph.count - 1] = String(last.dropLast()) + line.trimmingCharacters(in: .whitespaces)
                } else {
                    paragraph.append(line)
                }
            }
        }
        flushParagraph()
        flushTable()

        // One note for a run of the same skipped thing ("Formula skipped." once, not five times).
        segments = segments.enumerated().filter { i, seg in
            !(seg.kind == .note && i > 0 && segments[i - 1].kind == .note && segments[i - 1].text == seg.text)
        }.map(\.1)

        // The last item of a list gets a paragraph-sized pause.
        for i in segments.indices where segments[i].kind == .listItem {
            if i + 1 == segments.count || segments[i + 1].kind != .listItem { segments[i].pauseAfter = basePause[.paragraph]! }
        }
        for i in segments.indices { segments[i].pauseAfter *= options.pauseScale }
        if !segments.isEmpty { segments[segments.count - 1].pauseAfter = 0 }
        return segments
    }

    // MARK: - Tables

    static func tableSegments(_ rawRows: [[String]], headerMarked: Bool, options: ReadingOptions,
                               words: Announcements) -> [SpeechSegment] {
        let mode = options.mode
        let rows = rawRows
            .map { $0.map { SmartFilter.trimPauses(SmartFilter.speakable(TextRepair.fix($0), mode: mode)) } }
            .filter { $0.contains { !$0.isEmpty } }
        guard !rows.isEmpty else { return [] }

        if options.tableStyle == .skip {
            return [SpeechSegment(kind: .note, text: words.tableSkipped, pauseAfter: basePause[.note]!)]
        }

        let rowPause = basePause[.tableRow]!
        var out: [SpeechSegment] = []
        let hasHeader = rows.count >= 2 && (headerMarked || looksLikeHeader(rows[0]))

        if mode != .strict, options.tableStyle == .withHeaders, hasHeader {
            let header = rows[0]
            let data = rows.dropFirst()
            let columns = header.filter { !$0.isEmpty }
            out.append(SpeechSegment(kind: .tableIntro,
                                     text: words.tableIntro(rows: data.count, columns: columns),
                                     pauseAfter: basePause[.tableIntro]!))
            for row in data {
                let label = row.first ?? ""
                var pairs: [String] = []
                for (j, cell) in row.enumerated().dropFirst() where !cell.isEmpty {
                    let name = j < header.count ? header[j] : ""
                    pairs.append(name.isEmpty ? cell : "\(name) \(cell)")
                }
                let text: String
                if label.isEmpty { text = pairs.joined(separator: ", ") }
                else if pairs.isEmpty { text = label }
                else { text = "\(label): " + pairs.joined(separator: ", ") }
                out.append(SpeechSegment(kind: .tableRow, text: SmartFilter.finish(text, mode: mode), pauseAfter: rowPause))
            }
        } else {
            for row in rows {
                let text = row.filter { !$0.isEmpty }.joined(separator: mode == .strict ? " " : ", ")
                out.append(SpeechSegment(kind: .tableRow, text: SmartFilter.finish(text, mode: mode), pauseAfter: rowPause))
            }
        }
        out[out.count - 1].pauseAfter = basePause[.paragraph]!
        return out
    }

    /// A first row is a header when every cell is filled, none is just a number, and each is short.
    static func looksLikeHeader(_ row: [String]) -> Bool {
        guard !row.isEmpty else { return false }
        return row.allSatisfy { cell in
            let words = cell.split(separator: " ")
            let digitsOnly = cell.filter { !" .,%$€£:".contains($0) }.allSatisfy(\.isNumber)
            return !cell.isEmpty && !digitsOnly && words.count <= 5
        }
    }

    static func isAllCaps(_ s: String) -> Bool {
        let letters = s.filter(\.isLetter)
        return letters.count >= 4 && letters.allSatisfy(\.isUppercase)
    }
}

/// Short phrases the reader says itself, in the language being read.
struct Announcements {
    let language: String
    let strict: Bool

    private func end(_ s: String) -> String { strict ? s : s + "." }

    var codeSkipped: String {
        switch language {
        case "fr": return end("Bloc de code ignoré")
        case "de": return end("Codeblock übersprungen")
        case "es": return end("Bloque de código omitido")
        case "pt": return end("Bloco de código omitido")
        default: return end("Code block skipped")
        }
    }

    var tableSkipped: String {
        switch language {
        case "fr": return end("Tableau ignoré")
        case "de": return end("Tabelle übersprungen")
        case "es": return end("Tabla omitida")
        case "pt": return end("Tabela omitida")
        default: return end("Table skipped")
        }
    }

    var formulaSkipped: String {
        switch language {
        case "fr": return end("Formule ignorée")
        case "de": return end("Formel übersprungen")
        case "es": return end("Fórmula omitida")
        case "pt": return end("Fórmula omitida")
        default: return end("Formula skipped")
        }
    }

    /// Said in place of a formula inside a sentence.
    var formulaWord: String {
        switch language {
        case "fr": return "formule"
        case "de": return "Formel"
        case "es", "pt": return "fórmula"
        default: return "formula"
        }
    }

    func cjkSkipped(_ cjk: NonSpeech.CJK) -> String {
        let names: [String: [NonSpeech.CJK: String]] = [
            "fr": [.chinese: "Texte chinois ignoré", .japanese: "Texte japonais ignoré", .korean: "Texte coréen ignoré"],
            "de": [.chinese: "Chinesischer Text übersprungen", .japanese: "Japanischer Text übersprungen", .korean: "Koreanischer Text übersprungen"],
            "es": [.chinese: "Texto en chino omitido", .japanese: "Texto en japonés omitido", .korean: "Texto en coreano omitido"],
            "pt": [.chinese: "Texto em chinês omitido", .japanese: "Texto em japonês omitido", .korean: "Texto em coreano omitido"],
        ]
        let english: [NonSpeech.CJK: String] = [.chinese: "Chinese text skipped", .japanese: "Japanese text skipped", .korean: "Korean text skipped"]
        return end((names[language] ?? english)[cjk] ?? "Text skipped")
    }

    func tableIntro(rows: Int, columns: [String]) -> String {
        let cols = columns.joined(separator: ", ")
        switch language {
        case "fr": return "Tableau, \(rows) \(rows == 1 ? "ligne" : "lignes"). Colonnes : \(cols)."
        case "de": return "Tabelle, \(rows) \(rows == 1 ? "Zeile" : "Zeilen"). Spalten: \(cols)."
        case "es": return "Tabla, \(rows) \(rows == 1 ? "fila" : "filas"). Columnas: \(cols)."
        case "pt": return "Tabela, \(rows) \(rows == 1 ? "linha" : "linhas"). Colunas: \(cols)."
        default: return "Table, \(rows) \(rows == 1 ? "row" : "rows"). Columns: \(cols)."
        }
    }
}
