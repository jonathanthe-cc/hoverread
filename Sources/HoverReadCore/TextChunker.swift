import Foundation
import NaturalLanguage

/// Splits filtered text into sentence-sized chunks for the TTS engine, and guesses the language.
public enum TextChunker {
    /// Languages the Phonon 40m multilingual model speaks.
    public static let supportedLanguages = ["en", "fr", "de", "es", "pt"]

    public static func sentences(_ text: String, maxLength: Int = 260) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var out: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { out.append(contentsOf: splitLong(sentence, maxLength: maxLength)) }
            return true
        }
        return out
    }

    /// Merges sentences into synthesis chunks. Very short sentences ("Yes.") sound clipped on
    /// their own, and the model's intonation flows better across a couple of sentences.
    /// The first chunk stays small so speech starts quickly.
    public static func groups(_ sentences: [String], firstLimit: Int = 160, limit: Int = 340) -> [String] {
        var out: [String] = []
        var current = ""
        for sentence in sentences {
            let cap = out.isEmpty ? firstLimit : limit
            if current.isEmpty {
                current = sentence
            } else if current.count + 1 + sentence.count <= cap {
                current += " " + sentence
            } else {
                out.append(current)
                current = sentence
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Breaks an over-long sentence at commas, then at spaces.
    static func splitLong(_ sentence: String, maxLength: Int) -> [String] {
        guard sentence.count > maxLength else { return [sentence] }
        var chunks: [String] = []
        var current = ""
        for piece in sentence.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
            let candidate = current.isEmpty ? piece : current + "," + piece
            if candidate.count <= maxLength {
                current = candidate
            } else {
                if !current.isEmpty { chunks.append(current + ",") }
                current = piece
                while current.count > maxLength {
                    let limit = current.index(current.startIndex, offsetBy: maxLength)
                    let cut = current[..<limit].lastIndex(of: " ") ?? limit
                    chunks.append(String(current[..<cut]))
                    current = String(current[cut...])
                }
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Two-letter code among `supportedLanguages`; English when unsure.
    public static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .french, .german, .spanish, .portuguese]
        recognizer.processString(text)
        guard let (lang, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.5 else { return "en" }
        let code = lang.rawValue
        return supportedLanguages.contains(code) ? code : "en"
    }
}
