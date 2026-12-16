import Foundation
import NaturalLanguage

/// Makes review cards from a page on the device, without any model: it finds the key terms
/// (code names, named things, numbers with units, noun phrases that recur or appear in headings),
/// picks sentences that state something about them, and turns those into fill-in-the-blank and
/// multiple-choice cards, plus one "in your own words" card. Gemini writes better questions;
/// this is the private, always-available fallback.
public enum QuestionGenerator {
    public static func make(title rawTitle: String, text: String, focus: String? = nil,
                            cloze: Int = 3, choice: Int = 3) -> [ReviewQuestion] {
        let title = cleanTitle(rawTitle)
        let doc = parse(text)
        guard !doc.sentences.isEmpty else { return [] }
        var rng = Stable.Random(seed: Stable.hash(String(text.prefix(3000))))
        let terms = findTerms(doc, title: title)
        let bonus = doc.sentences.map { self.bonus($0) }

        var questions: [ReviewQuestion] = []
        var usedTerms = Set<String>()
        var picked = Set<Int>()
        var perSection: [Int: Int] = [:]
        var clozeLeft = cloze, choiceLeft = choice
        var pass = 0
        // Greedy: the sentence whose best still-unused term matters most. The first pass allows
        // two cards per section, so the deck covers the whole page rather than its first part.
        while clozeLeft > 0 || choiceLeft > 0 {
            var best: (index: Int, span: Span, score: Double)?
            for (i, sentence) in doc.sentences.enumerated() where !picked.contains(i) {
                if pass == 0, perSection[sentence.section, default: 0] >= 2 { continue }
                guard let span = bestSpan(in: sentence, terms: terms, excluding: usedTerms) else { continue }
                let score = span.term.score + bonus[i]
                if score > 0.8, score > best?.score ?? -.infinity { best = (i, span, score) }
            }
            guard let (index, span, _) = best else {
                if pass == 0 { pass = 1; continue } else { break }
            }
            picked.insert(index)
            let sentence = doc.sentences[index]
            let wantChoice = choiceLeft > 0 && (clozeLeft == 0 || questions.count % 2 == 1 || span.term.kind == .phrase && span.term.words > 1)
            var made: ReviewQuestion?
            if wantChoice { made = choiceCard(sentence, span: span, terms: terms, rng: &rng) }
            if made == nil, clozeLeft > 0 { made = clozeCard(sentence, span: span) }
            if made == nil, !wantChoice, choiceLeft > 0 { made = choiceCard(sentence, span: span, terms: terms, rng: &rng) }
            guard let q = made, q.isValid else { continue }
            if q.kind == .cloze { clozeLeft -= 1 } else { choiceLeft -= 1 }
            questions.append(q)
            usedTerms.insert(span.term.key)
            perSection[sentence.section, default: 0] += 1
        }
        // Cards in reading order, so a review walks through the page as you read it.
        let order = Dictionary(doc.sentences.enumerated().map { ($1.text, $0) }, uniquingKeysWith: { a, _ in a })
        questions.sort { (order[$0.explanation] ?? 0) < (order[$1.explanation] ?? 0) }
        let ranked = doc.sentences.indices.map { i in
            (index: i, score: bonus[i] + (doc.sentences[i].spans.compactMap { terms[$0.key]?.score }.max() ?? 0))
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        if let explain = explainCard(doc, scored: ranked, title: title, focus: focus) { questions.append(explain) }
        return questions
    }

    /// A short summary (the page's most informative sentences that stand on their own, in reading
    /// order) and its key terms, for lesson tiles, Obsidian notes and the knowledge graph.
    public static func digest(title rawTitle: String, text: String, sentences count: Int = 3, terms termCount: Int = 8)
        -> (summary: String, keyTerms: [String]) {
        let doc = parse(text)
        guard !doc.sentences.isEmpty else { return ("", []) }
        let terms = findTerms(doc, title: cleanTitle(rawTitle))
        let ranked = doc.sentences.indices.map { i in
            (index: i, score: bonus(doc.sentences[i]) + (doc.sentences[i].spans.compactMap { terms[$0.key]?.score }.max() ?? 0))
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        let ns = { (s: String) in NSRange(s.startIndex..., in: s) }
        let picked = ranked.map(\.index)
            .filter { dependentStart.firstMatch(in: doc.sentences[$0].text, range: ns(doc.sentences[$0].text)) == nil && doc.sentences[$0].words <= 40 }
            .prefix(count).sorted()
        let top = terms.values.sorted { $0.score != $1.score ? $0.score > $1.score : $0.key < $1.key }
            .filter { $0.kind != .number }.prefix(termCount).map(\.surface)
        return (picked.map { doc.sentences[$0].text }.joined(separator: " "), Array(top))
    }

    /// "Basic concepts of flexbox - CSS: Cascading Style Sheets | MDN" → "Basic concepts of flexbox".
    public static func cleanTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for sep in [" | ", " - ", " — ", " – ", " · "] {
            if let r = t.range(of: sep) {
                let head = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                if head.split(separator: " ").count >= 2 { t = head }
            }
        }
        return t
    }

    // MARK: - Document

    struct Sentence {
        var text: String
        var section: Int
        var heading: String?
        var indexInSection: Int
        var words: Int
        /// Candidate answers in the sentence, with their normalized keys.
        var spans: [(range: Range<String.Index>, kind: TermKind, key: String)] = []
    }

    struct Document {
        var sentences: [Sentence] = []
        var headings: [String] = []
    }

    static func parse(_ text: String) -> Document {
        var doc = Document()
        var inCode = false, inMath = false
        var section = 0
        var heading: String?
        var index = 0
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            // Formulas make no cards: `$$` blocks are skipped, and sentences with inline maths below.
            if inMath { if line.hasSuffix("$$") { inMath = false }; continue }
            if line.hasPrefix("$$") { inMath = !(line.count > 4 && line.hasSuffix("$$")); continue }
            if inCode || line.isEmpty || line.hasPrefix("|") { continue }
            if line.hasPrefix("#") {
                let h = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !h.isEmpty { heading = h; doc.headings.append(h); section += 1; index = 0 }
                continue
            }
            var body = Substring(line)
            for marker in ["- ", "• ", "* "] where body.hasPrefix(marker) { body = body.dropFirst(marker.count) }
            for s in TextChunker.sentences(String(body), maxLength: 400) {
                let words = s.split(whereSeparator: \.isWhitespace).count
                guard (6...45).contains(words), !s.hasSuffix("?"), !s.contains("://"),
                      !s.contains("$") || NonSpeech.markInlineLatex(s) == s,
                      let first = s.first, first.isLetter || first.isNumber || first == "\"" || first == "“" else { continue }
                let letters = s.filter { $0.isLetter }.count
                guard Double(letters) / Double(s.count) > 0.6 else { continue }
                let found = spans(in: s).map { (range: $0.0, kind: $0.1, key: AnswerCheck.normalize(String(s[$0.0]))) }
                doc.sentences.append(Sentence(text: s, section: section, heading: heading, indexInSection: index, words: words, spans: found))
                index += 1
            }
        }
        return doc
    }

    // MARK: - Terms

    enum TermKind { case code, name, number, phrase }

    struct Term {
        var key: String
        var surface: String
        var kind: TermKind
        var count = 0
        var score = 0.0
        /// Appears in the title or a heading.
        var emphasized = false
        var words: Int { key.split(separator: " ").count }
    }

    struct Span {
        var range: Range<String.Index>
        var term: Term
    }

    private static let codePattern = try! NSRegularExpression(
        pattern: #"(?<![\w-])(?:[A-Za-z_][\w]*(?:[-_.:][\w]+)+|[a-z]+[A-Z]\w*|\w+\(\))(?![\w-])"#)
    private static let numberPattern = try! NSRegularExpression(
        pattern: #"(?<![\w.,])\d{1,3}(?:,\d{3})*(?:\.\d+)?(?:\s?(?:%|ms|px|kb|mb|gb|em|rem|seconds|minutes|hours|days|years|percent))?(?![\w])|(?<![\w.,])(?:1[5-9]|20)\d{2}(?![\w])"#,
        options: [.caseInsensitive])

    /// Spans of candidate answers in one sentence, the most specific kind winning where they overlap.
    static func spans(in s: String) -> [(Range<String.Index>, TermKind)] {
        var out: [(Range<String.Index>, TermKind)] = []
        let ns = NSRange(s.startIndex..., in: s)
        for m in codePattern.matches(in: s, range: ns) { if let r = Range(m.range, in: s) { out.append((r, .code)) } }
        for m in numberPattern.matches(in: s, range: ns) {
            guard let r = Range(m.range, in: s) else { continue }
            let t = s[r]
            // A bare one-digit number ("2 items") makes a poor question.
            if t.count >= 2 || t.contains(where: { !$0.isNumber }) { out.append((r, .number)) }
        }

        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType])
        tagger.string = s
        let opts: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        tagger.enumerateTags(in: s.startIndex..<s.endIndex, unit: .word, scheme: .nameType, options: opts) { tag, r in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) { out.append((r, .name)) }
            return true
        }
        // Noun phrases: up to three adjectives/nouns ending in a noun ("flex container", "main axis").
        var run: [(Range<String.Index>, NLTag)] = []
        func emit(_ words: ArraySlice<(Range<String.Index>, NLTag)>) {
            var words = words
            while let last = words.last, last.1 != .noun { words.removeLast() }
            let usable = words.suffix(3)
            if let a = usable.first, let b = usable.last { out.append((a.0.lowerBound..<b.0.upperBound, .phrase)) }
        }
        func flush() {
            // The tagger often reads a verb as a noun ("property aligns items"). English compounds
            // rarely have a plural word before the head, so a plural-looking word inside the run
            // ends the phrase: "property | aligns | items", "Items | display".
            var start = 0
            for (i, w) in run.enumerated() where i < run.count - 1 {
                let word = s[w.0].lowercased()
                if word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), !word.hasSuffix("is") {
                    emit(run[start..<max(i, start + (i == start ? 1 : 0))])
                    start = i + 1
                }
            }
            if start < run.count { emit(run[start...]) }
            run.removeAll()
        }
        tagger.enumerateTags(in: s.startIndex..<s.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, r in
            let word = s[r].lowercased()
            if let tag, tag == .noun || tag == .adjective, !Words.common.contains(word), word.count >= 3,
               run.last.map({ s[$0.0.upperBound..<r.lowerBound].allSatisfy { $0 == " " } }) ?? true {
                run.append((r, tag))
            } else {
                flush()
                if let tag, tag == .noun || tag == .adjective, !Words.common.contains(word), word.count >= 3 { run.append((r, tag)) }
            }
            return true
        }
        flush()

        // Keep the most specific kind where spans overlap: code, then numbers, names, phrases.
        let rank: [TermKind: Int] = [.code: 0, .number: 1, .name: 2, .phrase: 3]
        var kept: [(Range<String.Index>, TermKind)] = []
        for span in out.sorted(by: { rank[$0.1]! < rank[$1.1]! }) where !kept.contains(where: { $0.0.overlaps(span.0) }) {
            kept.append(span)
        }
        return kept.sorted { $0.0.lowerBound < $1.0.lowerBound }
    }

    static func findTerms(_ doc: Document, title: String) -> [String: Term] {
        var terms: [String: Term] = [:]
        for sentence in doc.sentences {
            for span in sentence.spans where !span.key.isEmpty && !Words.common.contains(span.key) {
                terms[span.key, default: Term(key: span.key, surface: String(sentence.text[span.range]), kind: span.kind)].count += 1
            }
        }
        let emphasis = ([title] + doc.headings).map { " " + AnswerCheck.normalize($0) + " " }
        for (key, var t) in terms {
            var score: Double
            switch t.kind {
            case .code: score = 3
            case .name: score = 2.2
            case .number: score = 1.4
            case .phrase: score = 1 + 0.7 * Double(min(t.words, 3) - 1)
            }
            score *= 1 + log2(Double(min(t.count, 8)))
            t.emphasized = emphasis.contains { $0.contains(" \(key) ") }
            if t.emphasized { score *= 1.6 }
            if t.kind == .phrase, t.words == 1 { score *= key.count < 5 ? 0.5 : t.emphasized ? 1 : 0.7 }
            t.score = score
            terms[key] = t
        }
        return terms
    }

    // MARK: - Sentences

    private static let definitional = try! NSRegularExpression(
        pattern: #"\b(is|are|means|refers to|is called|are called|is known as|describes?|defines?|lets you|allows you to|is used to|are used to|consists? of|controls?|determines?)\b"#,
        options: [.caseInsensitive])
    /// Sentences starting like this lean on the one before ("It does…"), so they read badly on a card.
    private static let dependentStart = try! NSRegularExpression(
        pattern: #"^(it|its|this|that|these|those|they|their|he|she|here|there|such|then|so|but|and|also|or|however|instead|otherwise|which)\b"#,
        options: [.caseInsensitive])

    /// What makes a sentence good for a card, apart from its terms.
    static func bonus(_ s: Sentence) -> Double {
        let ns = NSRange(s.text.startIndex..., in: s.text)
        var score = 0.0
        if definitional.firstMatch(in: s.text, range: ns) != nil { score += 1.5 }
        if s.indexInSection == 0 { score += 0.6 }
        if (10...30).contains(s.words) { score += 0.5 }
        if dependentStart.firstMatch(in: s.text, range: ns) != nil { score -= 2.5 }
        return score
    }

    static func bestSpan(in s: Sentence, terms: [String: Term], excluding used: Set<String>) -> Span? {
        let normalizedSentence = " " + AnswerCheck.normalize(s.text) + " "
        return s.spans.compactMap { r, _, key -> Span? in
            guard var term = terms[key], !used.contains(key),
                  term.words * 2 < s.words, // the blank shouldn't be half the sentence
                  normalizedSentence.components(separatedBy: " \(key) ").count == 2 // only once, or the sentence gives it away
            else { return nil }
            term.surface = String(s.text[r])
            return Span(range: r, term: term)
        }.max { $0.term.score < $1.term.score }
    }

    // MARK: - Cards

    static func clozeCard(_ s: Sentence, span: Span) -> ReviewQuestion? {
        var prompt = s.text
        prompt.replaceSubrange(span.range, with: ReviewQuestion.blank)
        return ReviewQuestion(kind: .cloze, prompt: prompt, answer: span.term.surface, explanation: s.text, quote: s.text)
    }

    static func choiceCard(_ s: Sentence, span: Span, terms: [String: Term], rng: inout Stable.Random) -> ReviewQuestion? {
        let answer = span.term
        let sentenceWords = " " + AnswerCheck.normalize(s.text) + " "
        var pool = terms.values.filter { t in
            t.kind == answer.kind && t.key != answer.key && !sentenceWords.contains(" \(t.key) ")
                && !t.key.contains(answer.key) && !answer.key.contains(t.key)
                && (t.kind != .phrase || t.count >= 2 || t.emphasized) // a one-off phrase may be a misread
        }
        // Plausible first: terms that matter on this page, of a similar length.
        pool.sort {
            let a = $0.score - 0.3 * Double(abs($0.words - answer.words)), b = $1.score - 0.3 * Double(abs($1.words - answer.words))
            return a != b ? a > b : $0.key < $1.key
        }
        var distractors = Array(pool.prefix(3).map(\.surface))
        if distractors.count < 3, answer.kind == .number { distractors += numberVariants(answer.surface, avoiding: distractors) }
        guard distractors.count >= 3 else { return nil }
        var options = Array(distractors.prefix(3)) + [span.term.surface]
        options.shuffle(using: &rng)
        guard let index = options.firstIndex(of: span.term.surface) else { return nil }

        return ReviewQuestion(kind: .choice, prompt: choicePrompt(s.text, span: span), answer: span.term.surface,
                              options: options, answerIndex: index, explanation: s.text, quote: s.text)
    }

    /// "Flexbox is a one-dimensional layout method." → "Which of these is a one-dimensional layout method?"
    /// Otherwise the sentence with a blank to fill from the options.
    static func choicePrompt(_ text: String, span: Span) -> String {
        let head = text[text.startIndex..<span.range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
        if ["", "the", "a", "an"].contains(head) {
            let rest = text[span.range.upperBound...].trimmingCharacters(in: .whitespaces)
            for verb in ["is", "are", "means", "refers to", "lets you", "allows you to", "controls", "determines", "defines", "describes"]
            where rest.lowercased().hasPrefix(verb + " ") {
                var tail = rest.trimmingCharacters(in: CharacterSet(charactersIn: ".!;: "))
                tail = String(tail.dropFirst(verb.count + 1))
                if tail.split(separator: " ").count >= 3 { return "Which of these \(verb) \(tail)?" }
            }
        }
        var blanked = text
        blanked.replaceSubrange(span.range, with: ReviewQuestion.blank)
        return "Which completes the sentence?\n\(blanked)"
    }

    /// Wrong numbers close to the right one, keeping its unit: 1998 → 1995, 2001, 2004.
    public static func numberVariants(_ surface: String, avoiding: [String]) -> [String] {
        let digits = surface.prefix { $0.isNumber || $0 == "," || $0 == "." }
        let unit = surface.dropFirst(digits.count)
        guard let value = Double(digits.replacingOccurrences(of: ",", with: "")) else { return [] }
        let isYear = digits.count == 4 && unit.isEmpty && (1500...2099).contains(value)
        let candidates: [Double] = isYear ? [value - 3, value + 2, value + 5, value - 7]
            : value < 10 ? [value + 1, value * 2, value + 3, max(value - 1, 0)]
            : [value * 2, (value / 2).rounded(), value * 1.5, value + 10]
        var out: [String] = []
        for c in candidates where c != value {
            let text = (c.rounded() == c ? String(Int(c)) : String(c)) + unit
            if !out.contains(text), !avoiding.contains(text) { out.append(text) }
        }
        return out
    }

    /// "In your own words": the main idea of the page (or of the section you read), checked against
    /// its most informative sentences.
    static func explainCard(_ doc: Document, scored: [(index: Int, score: Double)], title: String, focus: String?) -> ReviewQuestion? {
        let ns = { (s: String) in NSRange(s.startIndex..., in: s) }
        let points = scored.lazy
            .map { doc.sentences[$0.index] }
            .filter { dependentStart.firstMatch(in: $0.text, range: ns($0.text)) == nil && $0.words <= 35 }
            .prefix(4)
        guard points.count >= 2 else { return nil }
        let inOrder = points.sorted { a, b in
            (doc.sentences.firstIndex { $0.text == a.text } ?? 0) < (doc.sentences.firstIndex { $0.text == b.text } ?? 0)
        }.map(\.text)
        let subject = focus ?? (title.isEmpty ? doc.headings.first ?? "this page" : title)
        return ReviewQuestion(kind: .explain,
                              prompt: "In your own words, explain “\(subject)”. What is it, and why does it matter?",
                              answer: inOrder.joined(separator: " "),
                              keyPoints: inOrder,
                              explanation: "Compare with the key points from the page.")
    }
}
