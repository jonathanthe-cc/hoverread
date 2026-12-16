import Foundation
import HoverReadCore

// Run with: swift run HoverReadChecks
// Exits non-zero if any check fails.

var failures = 0
var passes = 0

func check<T: Equatable>(_ name: String, _ got: T, _ expected: T) {
    if got == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL  \(name)\n      got:      \(String(reflecting: got))\n      expected: \(String(reflecting: expected))")
    }
}

func filter(_ s: String, _ mode: FilterMode = .smart) -> String { SmartFilter.apply(s, mode: mode) }

// MARK: SmartFilter — tables
check("markdown table", filter("| Name | Age |\n|------|-----|\n| Ana | 31 |"), "Name, Age. Ana, 31.")
check("tab-separated rows (from reader / ⌘C)", filter("Name\tAge\tCity\nAna\t31\tLisbon"), "Name, Age, City. Ana, 31, Lisbon.")
check("box-drawing table", filter("┌─────┬─────┐\n│ a   │ b   │\n├─────┼─────┤\n│ 1   │ 2   │\n└─────┴─────┘"), "a, b. 1, 2.")
check("ASCII table", filter("+---+---+\n| x | y |\n+---+---+"), "x, y.")
check("table without outer pipes", filter("Model | Size | Speed\n--- | --- | ---\nPhonon | 40M | fast"), "Model, Size, Speed. Phonon, 40M, fast.")
check("empty cells skipped", filter("| a |  | c |"), "a, c.")
check("separator row only", filter("|---|:---:|"), "")

// MARK: SmartFilter — markup and symbols
check("PRD markup example", filter("**Note:** see [docs](https://x.io) → §4"), "Note: see docs 4.")
check("PRD bullets example", filter("• item one ••• item two"), "item one item two.")
check("list items", filter("- First point\n- Second point"), "First point. Second point.")
check("numbered list", filter("1. Install\n2) Run"), "Install. Run.")
check("heading + paragraph", filter("## Results\nThe model works well."), "Results. The model works well.")
check("HTML and URLs", filter("Read <b>this</b> at https://example.com/page now."), "Read this at now.")
check("emoji dropped", filter("Great job 🎉!"), "Great job!")
check("code fence lines dropped", filter("```\nlet x = 1\n```"), "let x 1.")
check("rule line splits paragraphs", filter("Intro\n---\nNext"), "Intro. Next.")
check("blockquote", filter("> Quoted wisdom"), "Quoted wisdom.")

// MARK: SmartFilter — prose, numbers, languages
check("PDF line wrap + hyphenation", filter("This is a sen-\ntence that wraps\nacross lines."), "This is a sentence that wraps across lines.")
check("numbers keep meaning", filter("Revenue grew 12.5% to $1,200 in 1990–2000."), "Revenue grew 12.5% to $1,200 in 1990 to 2000.")
check("accents, apostrophes, dash pause", filter("Don't stop — l'été à São Paulo!"), "Don't stop, l'été à São Paulo!")
check("German umlauts and ß", filter("Größe: über 5 Meter"), "Größe: über 5 Meter.")
check("zero-width and nbsp", filter("Hel\u{200B}lo\u{00A0}world"), "Hello world.")
check("punctuation runs collapse", filter("Wait... what?!"), "Wait. what?")
check("time keeps colon", filter("Meet at 10:30"), "Meet at 10:30.")
check("ampersand", filter("R&D team"), "R and D team.")

// MARK: SmartFilter — modes
check("strict table", filter("| Name | Age |\n| Ana | 31 |", .strict), "Name Age Ana 31")
check("strict drops punctuation", filter("Hello, world! It costs $5.", .strict), "Hello world It costs 5")
check("off keeps text", filter("  | a | b |  ", .off), "| a | b |")

// MARK: TableBreaks
func cells(_ rows: [[String]]) -> [TableCell] {
    rows.enumerated().flatMap { r, row in row.map { TableCell(text: $0, row: r) } }
}
let table = cells([["Name", "Age", "City"], ["Ana", "31", "Lisbon"], ["Bo", "27", "Oslo"]])
func breaks(_ s: String) -> String? { TableBreaks.insert(into: s, cells: table)?.text }
check("glued table", breaks("NameAgeCityAna31LisbonBo27Oslo"), "Name\tAge\tCity\nAna\t31\tLisbon\nBo\t27\tOslo")
check("table with stray spaces", breaks("Name Age City Ana 31 Lisbon Bo 27 Oslo"), "Name\tAge\tCity\nAna\t31\tLisbon\nBo\t27\tOslo")
check("table with text around", breaks("Intro about Name.\nNameAgeCityAna31LisbonBo27Oslo\nAfter text"),
      "Intro about Name.\nName\tAge\tCity\nAna\t31\tLisbon\nBo\t27\tOslo\nAfter text")
check("partial first and last cell", breaks("geCityAna31LisbonBo2"), "ge\tCity\nAna\t31\tLisbon\nBo\t2")
check("no table", breaks("Just a sentence."), nil)
check("reader → filter end to end", filter(breaks("NameAgeCityAna31LisbonBo27Oslo")!), "Name, Age, City. Ana, 31, Lisbon. Bo, 27, Oslo.")

// MARK: TextChunker
check("sentence split", TextChunker.sentences("Name, Age. Ana, 31. Done!"), ["Name, Age.", "Ana, 31.", "Done!"])
let long = Array(repeating: "word", count: 120).joined(separator: " ")
check("long sentence split under limit", TextChunker.sentences(long).allSatisfy { $0.count <= 260 }, true)
check("long sentence keeps all words", TextChunker.sentences(long).joined(separator: " ").split(separator: " ").count, 120)
check("detect French", TextChunker.language(of: "Bonjour, comment allez-vous aujourd'hui ? Il fait très beau."), "fr")
check("detect German", TextChunker.language(of: "Guten Morgen, wie geht es Ihnen heute? Das Wetter ist schön."), "de")
check("detect English", TextChunker.language(of: "The quick brown fox jumps over the lazy dog."), "en")
check("unsure falls back to English", TextChunker.language(of: "42"), "en")

// MARK: WAV
func wav(_ samples: [Int16], rate: UInt32 = 24000) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + UInt32(samples.count * 2)); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
    for s in samples { u16(UInt16(bitPattern: s)) }
    return d
}
let decoded = WAV.decode(wav([0, 16384, -32768]))
check("WAV sample rate", decoded?.sampleRate, 24000)
check("WAV samples", decoded?.samples, [0, 0.5, -1])
check("WAV rejects junk", WAV.decode(Data("hello".utf8)) == nil, true)

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
