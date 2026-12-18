import CoreGraphics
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
check("markdown table, read with column names", filter("| Name | Age |\n|------|-----|\n| Ana | 31 |"), "Table, 1 row. Columns: Name, Age. Ana: Age 31.")
check("markdown table, row by row", SmartFilter.apply("| Name | Age |\n|------|-----|\n| Ana | 31 |", tableStyle: .rowByRow), "Name, Age. Ana, 31.")
check("tab-separated rows (from reader / ⌘C)", filter("Name\tAge\tCity\nAna\t31\tLisbon"), "Table, 1 row. Columns: Name, Age, City. Ana: Age 31, City Lisbon.")
check("box-drawing table (├─┼─┤ marks the header)", filter("┌─────┬─────┐\n│ a   │ b   │\n├─────┼─────┤\n│ 1   │ 2   │\n└─────┴─────┘"), "Table, 1 row. Columns: a, b. 1: b 2.")
check("ASCII table", filter("+---+---+\n| x | y |\n+---+---+"), "x, y.")
check("table without outer pipes", filter("Model | Size | Speed\n--- | --- | ---\nPhonon | 40M | fast"), "Table, 1 row. Columns: Model, Size, Speed. Phonon: Size 40M, Speed fast.")
check("empty cells skipped", filter("| a |  | c |"), "a, c.")
check("separator row only", filter("|---|:---:|"), "")

// MARK: SmartFilter — markup and symbols
check("markup example", filter("**Note:** see [docs](https://x.io) → §4"), "Note: see docs 4.")
check("bullets example", filter("• item one ••• item two"), "item one item two.")
check("list items", filter("- First point\n- Second point"), "First point. Second point.")
check("numbered list", filter("1. Install\n2) Run"), "Install. Run.")
check("heading + paragraph", filter("## Results\nThe model works well."), "Results. The model works well.")
check("HTML and URLs", filter("Read <b>this</b> at https://example.com/page now."), "Read this at now.")
check("emoji dropped", filter("Great job 🎉!"), "Great job!")
check("code block announced, not read", filter("Before.\n```\nlet x = 1\n```\nAfter."), "Before. Code block skipped. After.")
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
check("reader → filter end to end", filter(breaks("NameAgeCityAna31LisbonBo27Oslo")!), "Table, 2 rows. Columns: Name, Age, City. Ana: Age 31, City Lisbon. Bo: Age 27, City Oslo.")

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

// MARK: TextRepair — words that copy out of PDFs and web pages glued together
check("space after sentence end", TextRepair.fix("the end.Next one"), "the end. Next one")
check("space after comma", TextRepair.fix("apples,pears"), "apples, pears")
check("decimal and thousands untouched", TextRepair.fix("3.14 and 1,000 at 10:30"), "3.14 and 1,000 at 10:30")
check("camelCase glue", TextRepair.fix("wordsJoined together"), "words Joined together")
check("brand names untouched", TextRepair.fix("iPhone and macOS"), "iPhone and macOS")
check("letters glued to numbers", TextRepair.fix("see page12 and 12pages"), "see page 12 and 12 pages")
check("units untouched", TextRepair.fix("40M params, 5km, 3rd, mp3"), "40M params, 5km, 3rd, mp3")
check("citation markers dropped", TextRepair.fix("it is fast[12] and small [3, 4]."), "it is fast and small.")
check("shouting calmed", TextRepair.fix("PAGE 1 HEADING"), "Page 1 heading")
check("acronyms kept", TextRepair.fix("The USA and API"), "The USA and API")
check("footnote superscripts dropped", filter("Proven fast¹ and small²."), "Proven fast and small.")
check("asides become pauses", filter("The model (40M parameters) is fast."), "The model, 40M parameters, is fast.")
check("fractions keep slash", filter("Open 24/7, and/or later"), "Open 24/7, and or later.")

// MARK: SpeechPlanner — structure and pauses
func plan(_ s: String, _ o: ReadingOptions = ReadingOptions()) -> [SpeechSegment] { SpeechPlanner.plan(s, options: o) }
func kinds(_ s: String) -> [String] { plan(s).map(\.kind.rawValue) }
check("heading then paragraph", kinds("## Results\nThe model works well."), ["heading", "paragraph"])
check("plain short line is a heading", kinds("Introduction\n\nThis paper studies speech."), ["heading", "paragraph"])
check("capitals line is a heading", plan("PAGE 1 HEADING\n\nText follows here.").first?.text, "Page 1 heading.")
check("sentence is not a heading", kinds("This is a sentence."), ["paragraph"])
check("list items", kinds("- one\n- two\nAfter the list."), ["listItem", "listItem", "paragraph"])
check("list pauses: short between items, longer after the list",
      plan("- one\n- two\nAfter the list.").map(\.pauseAfter), [0.3, 0.5, 0])
check("heading pause", plan("## Results\nBody text.").first?.pauseAfter, 0.65)
check("pause scale", plan("## Results\nBody text.", ReadingOptions(pauseScale: 1.5)).first?.pauseAfter ?? 0, 0.65 * 1.5)
check("table kinds", kinds("A\tB\nx\ty"), ["tableIntro", "tableRow"])
check("numeric first row is not a header", filter("1\t2\n3\t4"), "1, 2. 3, 4.")
check("table skipped", SmartFilter.apply("A\tB\nx\ty", tableStyle: .skip), "Table skipped.")
check("strict table has no announcements", filter("Name\tAge\nAna\t31", .strict), "Name Age Ana 31")
check("French table intro", plan("Nom\tÂge\nAna\t31", ReadingOptions(language: "fr")).first?.text, "Tableau, 1 ligne. Colonnes : Nom, Âge.")
check("empty cells skipped in pairs", filter("Name\tAge\tCity\nAna\t\tLisbon"), "Table, 1 row. Columns: Name, Age, City. Ana: City Lisbon.")
check("off mode is one segment", plan("| a | b |", ReadingOptions(mode: .off)).map(\.text), ["| a | b |"])

// MARK: Chunk grouping
check("short sentences merge", TextChunker.groups(["Yes.", "No.", "Maybe."]), ["Yes. No. Maybe."])
let longS = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces) + "."
check("first chunk stays small", TextChunker.groups([longS, longS, longS]).first, longS)
check("later chunks are bigger", TextChunker.groups([longS, longS, longS, longS]).count, 3)

// MARK: AudioShaping
let padded = PCMAudio(samples: [Float](repeating: 0, count: 2400) + [Float](repeating: 0.5, count: 240) + [Float](repeating: 0, count: 4800), sampleRate: 24000)
let trimmedAudio = AudioShaping.trimmed(padded)
check("trim keeps 30 ms before and 60 ms after", trimmedAudio.samples.count, 720 + 240 + 1440)
check("silent audio untouched", AudioShaping.trimmed(PCMAudio(samples: [0, 0, 0], sampleRate: 24000)).samples.count, 3)
let fadedAudio = AudioShaping.faded(PCMAudio(samples: [Float](repeating: 1, count: 2000), sampleRate: 24000))
check("fade starts and ends at zero", [fadedAudio.samples.first!, fadedAudio.samples.last!], [0, 0])
check("fade leaves the middle", fadedAudio.samples[1000], 1)
check("silence length", AudioShaping.silence(seconds: 0.5, sampleRate: 24000).samples.count, 12000)


// MARK: - Article extraction (shapes taken from real Chromium/WebKit trees)

func T(_ s: String, y: CGFloat = 0) -> WebNode { WebNode(role: "AXStaticText", value: s, frame: CGRect(x: 0, y: y, width: 300, height: 20)) }
func G(_ kids: [WebNode], sub: String = "", cls: [String] = [], id: String = "", label: String = "", rd: String = "") -> WebNode {
    WebNode(role: "AXGroup", subrole: sub, roleDescription: rd, domID: id, classes: cls, label: label, children: kids)
}
func H(_ s: String, _ level: Int, y: CGFloat = 0) -> WebNode {
    WebNode(role: "AXHeading", domID: s.lowercased().replacingOccurrences(of: " ", with: "-"), title: s, level: level, frame: CGRect(x: 0, y: y, width: 300, height: 30), children: [T(s, y: y)])
}
func L(_ s: String) -> WebNode { WebNode(role: "AXLink", title: s, children: [T(s)]) }
func List(_ items: [[WebNode]]) -> WebNode { WebNode(role: "AXList", subrole: "AXContentList", children: items.map { G($0) }) }
let longPara = String(repeating: "Flexbox lays out items along one axis and shares space between them. ", count: 5)

let blog = WebNode(role: "AXWebArea", children: [
    G([G([L("Home"), L("Articles"), L("Guides")])], sub: "AXLandmarkNavigation"),
    G([
        G([G([L("HOME"), T(" / "), L("GUIDES")], cls: ["breadcrumbs"]),
           H("A Complete Guide to Flexbox", 1),
           G([T("By "), L("Chris"), T(" on May 28")]),
           G([T("Our comprehensive guide to flexbox layout.")])], sub: "AXSectionHeader"),
        G([G([
            H("CSS Flexbox Table of Contents", 4),
            List([[T("Part 1: "), L("Background")], [T("Part 2: "), L("Basics")], [T("Part 3: "), L("Properties")]]),
            G([WebNode(role: "AXButton", roleDescription: "disclosure triangle", children: [H("Background", 3, y: 400)]),
               G([T(longPara, y: 440)]),
               G([WebNode(role: "AXStaticText", value: "Note:", frame: CGRect(x: 0, y: 500, width: 40, height: 20)),
                  T(" it is one-dimensional.", y: 500)])], rd: "details"),
            H("display", 4, y: 600),
            G([T("This defines a flex container.", y: 640)]),
            G([G([T("CSS")]), G([T(".container {\n  display: flex;\n}")], sub: "AXCodeStyleGroup")], cls: ["wp-block-code"]),
            G([H("Flexbox Tricks!", 3, y: 900)]),
            G([H("Card title", 3), L("Author")], sub: "AXDocumentArticle", cls: ["in-article-card"]),
            G([T("Sponsored: buy hosting.")], cls: ["ad-slot"]),
            WebNode(role: "AXTable", hasColumnHeaders: true, children: [
                WebNode(role: "AXRow", children: [G([T("Property")]), G([T("Default")])]),
                WebNode(role: "AXRow", children: [G([T("order")]), G([T("0")])]),
            ]),
        ], cls: ["article-content"])], sub: "AXDocumentArticle", id: "post-1"),
    ], sub: "AXLandmarkMain"),
    G([H("Comments", 2), G([T("Great post!")]),
       G([WebNode(role: "AXTextArea", title: "Comment")], rd: "form")], cls: ["respond-area"]),
    G([G([L("About"), L("Legal")], sub: "AXLandmarkNavigation")], sub: "AXLandmarkContentInfo"),
    G([WebNode(role: "AXWebArea", children: [T("Ad frame")])]),
])

let article = ArticleExtractor.extract(blog)
check("article: title", article?.title, "A Complete Guide to Flexbox")
check("article: structure", article?.text, """
# A Complete Guide to Flexbox

By Chris on May 28.

Our comprehensive guide to flexbox layout.

### Background

\(longPara.trimmingCharacters(in: .whitespaces))

Note: it is one-dimensional.

#### display

This defines a flex container.

CSS.

```
```

### Flexbox Tricks!

| Property | Default |
|---|---|
| order | 0 |
""")
check("article: skipped", article?.skipped.map(\.rawValue).sorted(),
      ["ads", "comments", "embeds", "footer", "navigation", "related", "toc"].sorted())
check("article: no ads or comments in text", article.map { !$0.text.contains("Sponsored") && !$0.text.contains("Great post") }, true)
check("article: reads as a plan", SpeechPlanner.plan(article?.text ?? "").prefix(3).map(\.kind.rawValue), ["heading", "paragraph", "paragraph"])

let section = ArticleExtractor.extract(blog, sectionAt: 650)
check("section under pointer", section?.section, "display")
check("section text", section?.text.hasPrefix("#### display\n\nThis defines a flex container."), true)
let clamped = WebNode(role: "AXWebArea", children: [G([H("Top", 1, y: 100), G([T(longPara, y: 100)]),
    H("Scrolled past", 2, y: 100), G([T("Above the view.", y: 100)]), H("Visible", 2, y: 400), G([T("In view.", y: 420)]),
    H("Below", 2, y: 1049), G([T("Below the fold.", y: 1049)])], sub: "AXLandmarkMain")])
check("section: clamped frames", ArticleExtractor.extract(clamped, sectionAt: 500)?.section, "Visible")
check("section: scrolled past", ArticleExtractor.extract(clamped, sectionAt: 300)?.section, "Scrolled past")
check("pointer on title reads everything", ArticleExtractor.extract(blog, sectionAt: 5)?.section, nil)

// MDN-like: complementary sidebar with an ad, regions, a pre block, a feedback fieldset.
let docs = WebNode(role: "AXWebArea", children: [
    G([L("MDN")], sub: "AXLandmarkBanner"),
    G([H("<article>", 1),
       G([T("The "), T("article element represents a self-contained composition in a document.")]),
       G([G([L("Try it"), L("Attributes")], sub: "AXLandmarkNavigation"),
          WebNode(role: "AXLink", classes: ["placement-link"], children: [T("Your project on Hetzner")])], sub: "AXLandmarkComplementary"),
       G([H("Examples", 2), G([T("<article class=\"film_review\">")], sub: "AXPreformattedStyleGroup"),
          WebNode(role: "AXScrollArea", children: [WebNode(role: "AXWebArea", children: [T("Output")])])],
         sub: "AXLandmarkRegion", label: "Examples"),
       G([H("Help improve MDN", 2), G([T("Was this page helpful?"), WebNode(role: "AXButton", title: "Yes")], sub: "AXFieldset"),
          G([T("Last modified on Sep 10.")], cls: ["article-footer__last-modified"])],
         sub: "AXLandmarkRegion", cls: ["content-section", "article-footer"]),
      ], sub: "AXLandmarkMain"),
    G([G([L("HTML"), L("CSS")], sub: "AXLandmarkNavigation")], sub: "AXLandmarkComplementary"),
])
let mdn = ArticleExtractor.extract(docs)
check("docs: content kept, chrome dropped", mdn?.text, """
# <article>

The article element represents a self-contained composition in a document.

## Examples

```
```
""")
check("docs: skipped summary", mdn?.skippedSummary, "Skipped site header, sidebar, navigation, ads, embedded frames, footer")

// No landmarks at all: the densest block wins.
let plain = WebNode(role: "AXWebArea", children: [
    G([L("Home"), L("Blog")], cls: ["top"]),
    G([G([T(longPara)]), G([T("Second. " + longPara)])], cls: ["wrapper"]),
    G([T("Popular tags")], cls: ["sidebar"]),
])
check("no landmarks: densest block", ArticleExtractor.extract(plain)?.text.contains("Popular"), false)
check("no landmarks: text kept", ArticleExtractor.extract(plain)?.words, 2 * 5 * 12 + 1)
check("class tokens: header is not an ad", WebBoilerplate.byName(G([], cls: ["header", "shadow", "loading"])) == nil, true)
check("class tokens: ad slot", WebBoilerplate.byName(G([], cls: ["ad-slot"])), .ads)
check("class tokens: comment list", WebBoilerplate.byName(G([], id: "commentlist")), .comments)
let toc = WebNode(role: "AXWebArea", children: [G([H("Guide", 1), G([T(longPara)]),
    List([[L("Getting started with the thing")], [L("Configuration of the thing")], [L("Troubleshooting")], [L("FAQ")]]),
    G([T(longPara)])], sub: "AXLandmarkMain")])
check("link-only list dropped", ArticleExtractor.extract(toc)?.skipped, [.linkLists])
let bits = WebNode(role: "AXWebArea", children: [G([H("Page", 1), G([T(longPara)]),
    WebNode(role: "AXList", children: [G([T("• First point here.")]), G([T("2. Second point here.")])]),
    G([T("Docs "), L("on GitHub (external)")]),
    WebNode(role: "AXTable", hasColumnHeaders: true, children: [
        WebNode(role: "AXRow", children: [G([T("Feature")]), G([T("Chrome")]), G([T("Safari")])]),
        WebNode(role: "AXRow", children: [G([T("article")]), G([WebNode(role: "AXButton", title: "5")]), G([WebNode(role: "AXButton", title: "4")])]),
    ]),
    WebNode(role: "AXTable", hasColumnHeaders: true, children: [
        WebNode(role: "AXRow", children: [G([T("Specification")])]), WebNode(role: "AXRow", children: [G([T("HTML standard")])]),
    ])], sub: "AXLandmarkMain")])
check("markers, link hints, empty grids, one-column tables", ArticleExtractor.extract(bits)?.text.components(separatedBy: "\n\n").dropFirst(2).joined(separator: " / "),
      "- First point here.\n- Second point here. / Docs on GitHub. / Specification / HTML standard")
var refCounter = 0
func numbered(_ n: WebNode) -> WebNode {
    var n = n
    if n.role == "AXStaticText" { n.ref = refCounter; refCounter += 1 }
    n.children = n.children.map(numbered)
    return n
}
let numberedDocs = numbered(docs)
let kept = ArticleExtractor.extract(numberedDocs)?.sourceRefs ?? []
check("article keeps refs of what it reads, in order", kept, kept.sorted())
check("article refs skip dropped parts", kept.count, 4) // h1, two intro texts, "Examples"

// MARK: - Text alignment (reading marker)

func spans(_ source: String, _ spoken: [String]) -> [String?] {
    var aligner = TextAligner(source: source)
    let u = Array(source.utf16)
    return spoken.map { s in aligner.locate(s).map { String(decoding: u[$0], as: UTF16.self) } }
}
check("align: plain sentences", spans("The quick brown fox. It jumps over the dog!", ["The quick brown fox.", "It jumps over the dog."]),
      ["The quick brown fox", "It jumps over the dog"])
check("align: table announcements and rows", spans("| Name | Age |\n|---|---|\n| Ana | 31 |\n| Bo | 27 |",
      ["Table, 2 rows.", "Columns: Name, Age.", "Ana: Age 31.", "Bo: Age 27."]),
      [nil, "Name | Age", "Ana | 31", "Bo | 27"])
check("align: repaired words", spans("See wordsLikeThis on page12, then stop.", ["See words like this on page 12, then stop."]),
      ["See wordsLikeThis on page12, then stop"])
check("align: repeats move forward", spans("the cat. the cat. the dog.", ["the cat.", "the cat.", "the dog."]),
      ["the cat", "the cat", "the dog"])
check("align: offsets are UTF-16", spans("Hi 😉 there, friend. Bye now.", ["Hi there, friend.", "Bye now."]),
      ["Hi 😉 there, friend", "Bye now"])
check("align: announcement misses", spans("Before.\n```\ncode\n```\nAfter it.", ["Before.", "Code block skipped.", "After it.", "Gone."]),
      ["Before", "code", "After it", nil])
check("align: accents and case", spans("CAFÉ crème brûlée", ["Café crème brûlée."]), ["CAFÉ crème brûlée"])

check("aria label advertisement", WebBoilerplate.byName(G([], label: "Advertisement")), .ads)

// Hugging Face style: main holds a tag header, a big data preview and the card (class "prose").
let para = { (t: String) in WebNode(role: "AXGroup", children: [WebNode(role: "AXStaticText", value: t)]) }
let hfPage = WebNode(role: "AXWebArea", children: [
    WebNode(role: "AXGroup", subrole: "AXLandmarkMain", children: [
        WebNode(role: "AXGroup", subrole: "AXSectionHeader", children: [
            WebNode(role: "AXHeading", title: "Datasets: org / data Copy dataset name Like 151", level: 1,
                    children: [WebNode(role: "AXStaticText", value: "Datasets: org / data")]),
            para("Tasks: Text Generation Modalities: Text Formats: parquet"),
        ]),
        WebNode(role: "AXGroup", children: [para("Dataset Viewer")] + (1...30).map { para("row \($0): " + String(repeating: "sample web text ", count: 8)) }),
        WebNode(role: "AXGroup", classes: ["prose", "hf-sanitized"], children: [
            WebNode(role: "AXHeading", title: "Data card", level: 1, children: [WebNode(role: "AXStaticText", value: "Data card")]),
            para(String(repeating: "This corpus is a filtered web dataset for pretraining. ", count: 12)),
        ]),
    ]),
])
let hf = ArticleExtractor.extract(hfPage)
check("content body: reads the card, not the data preview", hf?.text.hasPrefix("# Data card\n\nThis corpus") == true && hf?.text.contains("row 1") == false, true)
check("content body: says page extras were skipped", hf?.skipped.contains(.extras), true)
check("heading: own text, not button labels", ArticleExtractor.extract(WebNode(role: "AXWebArea", children: [
    WebNode(role: "AXGroup", subrole: "AXLandmarkMain", children: [hfPage.children[0].children[0].children[0], para(String(repeating: "Body text here. ", count: 20))])]))?.title,
    "Datasets: org / data")

// MARK: - Review cards

let flexbox = """
# Basic concepts of flexbox

The Flexible Box Layout Module, usually referred to as flexbox, is a one-dimensional layout model for distributing space between items. Flexbox gives you control over alignment, direction and order of items in a container.

## The two axes of flexbox

When working with flexbox you need to think in terms of two axes: the main axis and the cross axis. The main axis is defined by the flex-direction property, and the cross axis runs perpendicular to it. Everything we do with flexbox refers back to these axes.

The flex-direction property has four possible values: row, row-reverse, column and column-reverse. If you choose row, the main axis runs along the row in the inline direction.

## The flex container

An area of a document that is laid out using flexbox is called a flex container. To create a flex container, we set the value of the area's display property to flex. The direct children of that container become flex items.

- Items display in a row, because the default flex-direction is row.
- The flex-wrap property is set to nowrap by default.

## Alignment

The justify-content property aligns items on the main axis. The align-items property aligns items on the cross axis, and its initial value is stretch. Browsers have supported flexbox without prefixes since 2017, when Safari 11 shipped it.

```
.box { display: flex; }
```

| Property | Axis |
|---|---|
| justify-content | main |
"""

let cards = QuestionGenerator.make(title: "Basic concepts of flexbox - CSS: Cascading Style Sheets | MDN", text: flexbox)
if ProcessInfo.processInfo.environment["SHOW_CARDS"] != nil {
    for c in cards { print("[\(c.kind)] \(c.prompt)\n   → \(c.answer) \(c.options)\n") }
}
check("review: 3 blanks, 3 choices, 1 own words", cards.map(\.kind).filter { $0 == .cloze }.count * 100
      + cards.map(\.kind).filter { $0 == .choice }.count * 10 + cards.map(\.kind).filter { $0 == .explain }.count, 331)
check("review: every card valid", cards.allSatisfy(\.isValid), true)
check("review: blanks hide their answer", cards.filter { $0.kind == .cloze }.allSatisfy {
    $0.explanation == $0.prompt.replacingOccurrences(of: ReviewQuestion.blank, with: $0.answer) }, true)
check("review: choice answer is among options", cards.filter { $0.kind == .choice }.allSatisfy { $0.options[$0.answerIndex] == $0.answer }, true)
check("review: no cards from code or tables", cards.contains { $0.prompt.contains("display: flex;") || $0.prompt.contains("| main") }, false)
check("review: own-words card names the page", cards.last?.prompt.contains("“Basic concepts of flexbox”"), true)
check("review: same page, same cards", QuestionGenerator.make(title: "Basic concepts of flexbox", text: flexbox).map(\.prompt),
      cards.map(\.prompt))
check("review: too short for cards", QuestionGenerator.make(title: "x", text: "Hello there."), [])
check("clean title", QuestionGenerator.cleanTitle("Basic concepts of flexbox - CSS: Cascading Style Sheets | MDN"), "Basic concepts of flexbox")
check("clean title keeps short heads", QuestionGenerator.cleanTitle("Swift - The Basics"), "Swift - The Basics")
check("number variants keep units", QuestionGenerator.numberVariants("40 ms", avoiding: []), ["80 ms", "20 ms", "60 ms", "50 ms"])
check("year variants", QuestionGenerator.numberVariants("2017", avoiding: ["2019"]), ["2014", "2022", "2010"])

check("answer: exact", AnswerCheck.matches("flex-direction", answer: "flex-direction"), true)
check("answer: case, spaces, punctuation", AnswerCheck.matches(" Flex Direction ", answer: "flex-direction"), true)
check("answer: one typo", AnswerCheck.matches("flex-diretion", answer: "flex-direction"), true)
check("answer: plural", AnswerCheck.matches("boxes", answer: "box"), true)
check("answer: plural -s", AnswerCheck.matches("flex items", answer: "flex item"), true)
check("answer: leading article", AnswerCheck.matches("the main axis", answer: "main axis"), true)
check("answer: wrong word", AnswerCheck.matches("cross axis", answer: "main axis"), false)
check("answer: short words exact", AnswerCheck.matches("rows", answer: "row"), true)
check("answer: short typo rejected", AnswerCheck.matches("raw", answer: "row"), false)
check("answer: numbers exact", AnswerCheck.matches("2016", answer: "2017"), false)
check("answer: accepted alternative", AnswerCheck.matches("Flexible Box", answer: "flexbox", accepted: ["flexible box"]), true)
check("answer: empty", AnswerCheck.matches("  ", answer: "x"), false)
check("answer: accents", AnswerCheck.matches("cafe", answer: "Café"), true)

let points = ["Flexbox lays out items in one dimension.", "The main axis follows flex-direction.", "Justify-content aligns on the main axis."]
let good = AnswerCheck.coverage(of: "Flexbox arranges items in a single dimension, along a main axis set by flex-direction, and justify-content aligns them along it.", keyPoints: points)
check("own words: good answer covers all", good.score, 1)
let poor = AnswerCheck.coverage(of: "It is about colours and fonts.", keyPoints: points)
check("own words: poor answer misses", poor.score < 0.2 && poor.missed.count == 3, true)

var schedule = ReviewSchedule(createdAt: Date(timeIntervalSince1970: 0))
check("schedule: first review tomorrow", schedule.due.timeIntervalSince1970, 86_400)
let day = { (d: Double) in Date(timeIntervalSince1970: d * 86_400) }
schedule.record(score: 0.9, at: day(1)); check("fsrs: first good → 3 days", schedule.due, day(4))
var forgot = ReviewSchedule(createdAt: day(0)); forgot.record(score: 0.2, at: day(1))
check("fsrs: first forgotten → tomorrow", forgot.due, day(2))
var gaps: [Double] = []
var t = day(1), s2 = ReviewSchedule(createdAt: day(0))
for _ in 0..<5 { s2.record(score: 0.9, at: t); gaps.append(s2.due.timeIntervalSince(t) / 86_400); t = s2.due }
check("fsrs: waits grow with each good review", zip(gaps, gaps.dropFirst()).allSatisfy { $0 < $1 } && gaps.last! > 30, true)
let before = s2.stability!
s2.record(score: 0.1, at: t)
if ProcessInfo.processInfo.environment["SHOW_CARDS"] != nil { print("lapse:", before, s2.stability!, s2.due.timeIntervalSince(t) / 86_400, s2.lapses as Any) }
check("fsrs: a lapse shortens the wait", s2.stability! < before / 2 && s2.due.timeIntervalSince(t) <= 2 * 86_400 && s2.lapses == 1, true)
var hard = ReviewSchedule(createdAt: day(0)); hard.record(score: 0.9, at: day(1)); hard.record(score: 0.6, at: day(4))
var easy = ReviewSchedule(createdAt: day(0)); easy.record(score: 0.9, at: day(1)); easy.record(score: 1, at: day(4))
let goodDue = day(4).addingTimeInterval(gaps[1] * 86_400)
check("fsrs: hard < good < easy", hard.due < goodDue && goodDue < easy.due, true)
check("fsrs: difficulty rises after hard", hard.difficulty! > easy.difficulty!, true)
var capped = ReviewSchedule(createdAt: day(0)); t = day(1)
for _ in 0..<20 { capped.record(score: 1, at: t); t = capped.due }
check("fsrs: caps at a year, mastered", capped.isMastered && capped.due.timeIntervalSince(capped.lastReview!) <= 365 * 86_400 && capped.strength == 5, true)
var early = ReviewSchedule(createdAt: day(0)); early.record(score: 0.9, at: day(1)); let s0 = early.stability!
early.record(score: 1, at: day(1.2))
check("fsrs: same-day practice is a small nudge", early.stability! > s0 && early.stability! < s0 * 1.6, true)
// Old lesson files (fixed steps, no stability) still load and schedule.
let old = try! JSONDecoder().decode(ReviewSchedule.self, from: Data(#"{"due":0,"step":2}"#.utf8))
check("fsrs: old schedules decode", old.stability == nil && old.step == 2, true)

check("lesson key: URL without fragment, plus section",
      Lesson.key(url: "https://developer.mozilla.org/en-US/docs/flexbox#axes", section: "Alignment", appName: "Safari", title: "t", text: ""),
      "https://developer.mozilla.org/en-US/docs/flexbox#§Alignment")
check("lesson key: passages by app, title and text",
      Lesson.key(url: nil, section: nil, appName: "Notes", title: "a", text: "Same text") == Lesson.key(url: nil, section: nil, appName: "Notes", title: "a", text: "same  text!"), true)
check("lesson host", Lesson(key: "k", title: "t", url: "https://www.example.com/a", appName: "x", text: "", createdAt: .now).host, "example.com")

func geminiResponse(_ inner: String) -> Data {
    let escaped = String(data: try! JSONSerialization.data(withJSONObject: [inner], options: .fragmentsAllowed), encoding: .utf8)!.dropFirst().dropLast()
    return Data(#"{"candidates":[{"content":{"parts":[{"text":\#(escaped)}]}}]}"#.utf8)
}
let goodJSON = """
{"cloze":[{"sentence":"The ______ property sets the main axis.","answer":"flex-direction","accepted":["flex direction"]},
          {"sentence":"No blank here.","answer":"x"},
          {"sentence":"The main axis ____ is the main axis.","answer":"main axis"}],
 "choice":[{"question":"Which aligns on the cross axis?","options":["align-items","justify-content","gap","order"],"answer_index":0,"explanation":"align-items works across."},
           {"question":"Bad index","options":["a","b","c"],"answer_index":5},
           {"question":"Duplicates","options":["a","a","b","c"],"answer_index":0}],
 "explain":{"question":"Explain flexbox axes.","key_points":["Main axis follows flex-direction","Cross axis is perpendicular"],"model_answer":"Flexbox has two axes."}}
"""
let parsed = GeminiReview.parseQuestions(geminiResponse(goodJSON)) ?? []
check("gemini: keeps valid cards, drops broken ones", parsed.map(\.kind), [.cloze, .choice, .explain])
check("gemini: blanks normalized", parsed.first?.prompt, "The ____ property sets the main axis.")
check("gemini: fenced JSON accepted", GeminiReview.parseQuestions(geminiResponse("```json\n" + goodJSON + "\n```"))?.count, 3)
check("gemini: missing a kind → on-device instead", GeminiReview.parseQuestions(geminiResponse(#"{"cloze":[],"choice":[],"explain":{"question":"q","key_points":["a"],"model_answer":"m"}}"#)) == nil, true)
check("gemini: garbage", GeminiReview.parseQuestions(Data("nope".utf8)) == nil, true)
check("gemini: grade", GeminiReview.parseGrade(geminiResponse(#"{"score":1.4,"feedback":"Nice.","missed":[]}"#)), GeminiReview.Grade(score: 1, feedback: "Nice.", missed: []))
let request = String(data: GeminiReview.gradeRequest(parsed.last!, answer: "my words"), encoding: .utf8) ?? ""
check("gemini: grading sends the answer, not the page", request.contains("my words") && !request.contains("Title:"), true)

// A ~3,000-word article: cards should come quickly enough to make on the main thread.
let longArticle = (1...14).map { flexbox.replacingOccurrences(of: "flexbox", with: "flexbox\($0)") }.joined(separator: "\n\n")
let started = Date()
let longCards = QuestionGenerator.make(title: "Long", text: longArticle)
let elapsed = Date().timeIntervalSince(started)
if ProcessInfo.processInfo.environment["SHOW_CARDS"] != nil { print("long article: \(longArticle.split(separator: " ").count) words, \(longCards.count) cards in \(elapsed)s") }
check("review: long article under a second", elapsed < 1.0, true)

let chime = Chime.samples()
check("chime: soft peak, no clipping", chime.map(abs).max().map { $0 <= 0.33 && $0 > 0.25 }, true)
check("chime: starts silent (no click)", chime.prefix(20).map(abs).max().map { $0 < 0.02 }, true)
check("chime: ends silent", chime.suffix(50).map(abs).max().map { $0 < 0.001 }, true)
check("chime: about two seconds", chime.count, 83_790)
check("chime: valid WAV", WAV.decode(Chime.wav())?.samples.count, 83_790)

// Links back to the exact sentence.
check("fragment: short quote whole", TextFragment.directive(for: "The main axis follows flex-direction."), "The%20main%20axis%20follows%20flex%2Ddirection")
check("fragment: long quote as start,end",
      TextFragment.directive(for: "Flexbox lays out items in one dimension at a time, either as a row or as a column."),
      "Flexbox%20lays%20out%20items,or%20as%20a%20column")
let linked = Lesson(key: "k", title: "Flex", url: "https://example.com/flex#old", appName: "Safari", text: "", createdAt: .now)
check("fragment: link replaces the old anchor", linked.link(to: "The main axis follows flex-direction.")?.absoluteString,
      "https://example.com/flex#:~:text=The%20main%20axis%20follows%20flex%2Ddirection")
check("fragment: no URL, no link", Lesson(key: "k", title: "t", appName: "Notes", text: "", createdAt: .now).link(to: "a b c d"), nil as URL?)

let quoted = [ReviewQuestion(kind: .cloze, prompt: "p", answer: "a", quote: "The main axis is defined by the flex-direction property."),
              ReviewQuestion(kind: .cloze, prompt: "p", answer: "a", quote: "The main axis is invented here.")]
check("gemini: quotes kept only if on the page", GeminiReview.verifyQuotes(quoted, in: flexbox).map { $0.quote != nil }, [true, false])
let deckJSON = goodJSON.replacingOccurrences(of: #""explain":"#, with: #""summary":"Flexbox aligns items along two axes.","explain":"#)
check("gemini: summary parsed", GeminiReview.parseDeck(geminiResponse(deckJSON))?.summary, "Flexbox aligns items along two axes.")
let dig = QuestionGenerator.digest(title: "Flexbox", text: flexbox)
check("digest: a summary and key terms", !dig.summary.isEmpty && dig.summary.count < 600 && dig.keyTerms.count >= 3, true)
if ProcessInfo.processInfo.environment["SHOW_CARDS"] != nil { print("digest:", dig.summary, dig.keyTerms) }

// Knowledge graph.
let graphJSON = #"""
{"concepts":[{"name":"Flexbox","description":"One-dimensional CSS layout.","lessons":[0,7],"related":[{"name":"css grid","relation":"contrasts with"},{"name":"Nowhere","relation":"x"}]},
 {"name":"CSS Grid","description":"Two-dimensional layout.","lessons":[1],"related":[{"name":"CSS Grid","relation":"self"}]},
 {"name":"flexbox","description":"duplicate","lessons":[1],"related":[]},
 {"name":"Orphan","description":"","lessons":[],"related":[]}]}
"""#
let graph = GeminiReview.parseGraph(geminiResponse(graphJSON), lessonCount: 2)
check("graph: duplicates and orphans dropped", graph?.concepts.map(\.name), ["Flexbox", "CSS Grid"])
check("graph: bad lesson indexes dropped", graph?.concepts.first?.lessons, [0])
check("graph: links canonical, no dangling or self links", graph?.concepts.map { $0.related.map(\.name) }, [["CSS Grid"], []])
let graphReq = String(data: GeminiReview.graphRequest([.init(title: "Flex", summary: "S", keyTerms: ["axis"])], existingConcepts: []), encoding: .utf8) ?? ""
check("graph: request sends summaries, not page text", graphReq.contains("Key terms: axis") && !graphReq.contains("justify-content"), true)
check("obsidian: clean names", ObsidianNote.cleanName("  A/B: [test]?  #1. "), "A B test 1")

// Obsidian notes.
var note = Lesson(key: "k", title: "Flexbox guide", url: "https://example.com/flex", appName: "Safari", text: flexbox, createdAt: day(0))
note.questions = QuestionGenerator.make(title: "Flexbox guide", text: flexbox)
note.summary = "Flexbox aligns items."
let first = ObsidianNote.render(note, concepts: ["Flexbox"], existing: nil)
check("obsidian: managed front matter", first.hasPrefix("---\nhoverread: managed\ntitle: \"Flexbox guide\""), true)
check("obsidian: summary, concept link, cards", first.contains("> [!summary]\n> Flexbox aligns items.") && first.contains("[[Concepts/Flexbox|Flexbox]]") && first.contains("> [!question]-"), true)
check("obsidian: cards link to the sentence", first.contains("#:~:text="), true)
let edited = first + "I should try this on my blog.\n"
let second = ObsidianNote.render(note, concepts: [], existing: edited)
check("obsidian: my notes survive a sync", second.hasSuffix("## My notes\n\nI should try this on my blog.\n"), true)
check("obsidian: hand-made files are left alone", ObsidianNote.isManaged("# My own note\n"), false)
check("obsidian: own files managed", ObsidianNote.isManaged(first) && ObsidianNote.isManaged(nil), true)
let conceptNote = ObsidianNote.renderConcept(graph!.concepts[0], lessons: [note], existing: nil)
check("obsidian: concept note links lessons and concepts",
      conceptNote.contains("[[HoverRead/Flexbox guide|Flexbox guide]]") && conceptNote.contains("contrasts with [[Concepts/CSS Grid|CSS Grid]]"), true)

// Daily recall: sentences from your reading with a word to remember.
var saved = Lesson(key: "s", title: "Saved", appName: "Notes",
                   text: "A hash table stores values by key. Lookups in a hash table take constant time on average.", createdAt: day(0))
saved.savedByHand = true
var rested = note; rested.schedule.due = day(500); saved.schedule.due = day(500)
let today = DailyHighlights.pick(from: [rested, saved], on: day(100))
check("recall: same all day", today, DailyHighlights.pick(from: [rested, saved], on: day(100).addingTimeInterval(3600)))
check("recall: one per lesson first", Set(today.prefix(2).map(\.lessonID)).count, 2)
var twin = rested; twin.id = UUID()
let twins = DailyHighlights.pick(from: [rested, twin], on: day(100), count: 6)
check("recall: a sentence shows once", Set(twins.map(\.text)).count, twins.count)
check("recall: changes day to day", (101..<108).contains { DailyHighlights.pick(from: [rested, saved], on: day(Double($0))) != today }, true)
let asked = DailyHighlights.pick(from: [rested, saved], on: day(100), count: 50)
check("recall: every one hides its answer", asked.count >= 3 && asked.allSatisfy {
    $0.question.contains(ReviewQuestion.blank) && $0.text.localizedCaseInsensitiveContains($0.answer) && !ReviewQueue.gives(away: [$0.answer], title: $0.question)
}, true)
check("recall: lessons due for review are left out", DailyHighlights.pick(from: [note, saved], on: day(100), count: 50).allSatisfy { $0.lessonID == saved.id }, true)
check("recall: all mentions blanked, whole words only", DailyHighlights.blank("row", in: "A row is a Row, not a narrow arrow."), "A ____ is a ____, not a narrow arrow.")
check("recall: no blank when part would still show", DailyHighlights.blank("flex", in: "Set flex with flex-direction."), nil as String?)
check("recall: no blank when the term isn't there", DailyHighlights.blank("grid", in: "Flexbox is one-dimensional."), nil as String?)

// Review order: cards of different lessons mixed.
let deckKinds: [QuestionKind] = [.cloze, .cloze, .cloze, .choice, .choice, .choice, .explain]
func mixedQueue(_ lessons: Int, seed: UInt64) -> [ReviewQueue.Card] {
    var rng = Stable.Random(seed: seed)
    return ReviewQueue.mixed(Array(repeating: deckKinds, count: lessons), using: &rng)
}
func neighbours(_ q: [ReviewQueue.Card], _ same: (ReviewQueue.Card, ReviewQueue.Card) -> Bool) -> Int { zip(q, q.dropFirst()).filter { same($0, $1) }.count }
check("mix: every card once", (1...8).allSatisfy { n in
    let q = mixedQueue(n, seed: 7)
    return q.count == n * 7 && Set(q.map { $0.lesson * 100 + $0.question }).count == q.count
}, true)
check("mix: never the same lesson twice in a row", (2...8).allSatisfy { n in (0..<20).allSatisfy { neighbours(mixedQueue(n, seed: $0)) { $0.lesson == $1.lesson } == 0 } }, true)
check("mix: own-words card closes each lesson", (1...8).allSatisfy { n in
    let q = mixedQueue(n, seed: 3)
    return (0..<n).allSatisfy { l in q.last { $0.lesson == l }?.question == 6 }
}, true)
check("mix: kinds alternate in a single lesson", neighbours(mixedQueue(1, seed: 1)) { deckKinds[$0.question] == deckKinds[$1.question] }, 0)
check("mix: first lessons finish early in a long session", Set(mixedQueue(9, seed: 5).prefix(21).map(\.lesson)), [0, 1, 2])
check("mix: four lessons make two pairs", Set(mixedQueue(4, seed: 5).prefix(14).map(\.lesson)), [0, 1])
var uneven = Stable.Random(seed: 2)
check("mix: uneven lessons and empty input", [ReviewQueue.mixed([[.cloze, .choice, .cloze], [.cloze], []], using: &uneven).count, ReviewQueue.mixed([], using: &uneven).count], [4, 0])
check("title: hidden only when it holds the answer", [ReviewQueue.gives(away: ["Flexbox"], title: "Basic concepts of flexbox"),
      ReviewQueue.gives(away: ["flex"], title: "Basic concepts of flexbox"), ReviewQueue.gives(away: [""], title: "Flexbox")], [true, false, false])

// Pages read from a link: DOM JSON → the same tree the Accessibility API gives.
let domJSON = #"""
{"r":"AXWebArea","t":"Flexbox guide","k":[{"r":"AXGroup","k":[
 {"r":"AXGroup","s":"AXLandmarkNavigation","k":[{"r":"AXLink","k":[{"r":"AXStaticText","v":"Home"}]},{"r":"AXLink","k":[{"r":"AXStaticText","v":"Docs"}]}]},
 {"r":"AXGroup","s":"AXLandmarkMain","k":[
  {"r":"AXHeading","n":1,"k":[{"r":"AXStaticText","v":"Flexbox guide"}]},
  {"r":"AXGroup","k":[{"r":"AXStaticText","v":"Flexbox lays out items in "},{"r":"AXGroup","s":"HRInline","k":[{"r":"AXStaticText","v":"one dimension"}]},{"r":"AXStaticText","v":" at a time, as a row or a column. It is the simplest way to align things on a page and it works in every browser today."}]},
  {"r":"AXHeading","n":2,"k":[{"r":"AXStaticText","v":"Axes"}]},
  {"r":"AXGroup","k":[{"r":"AXStaticText","v":"The main axis follows flex-direction, and the cross axis runs across it. Justify-content aligns items on the main axis while align-items works on the cross axis."}]}]},
 {"r":"AXGroup","s":"AXLandmarkContentInfo","k":[{"r":"AXStaticText","v":"© 2026 Example"}]}]}]}
"""#
let dom = DOMTree.parse(Data(domJSON.utf8))
check("dom: parsed with title", dom?.title, "Flexbox guide")
let fromLink = dom.flatMap { ArticleExtractor.extract($0.page) }
check("dom: inline elements stay in the sentence", fromLink?.text.contains("items in one dimension at a time") ?? false, true)
check("dom: nav and footer skipped, headings kept",
      fromLink.map { !$0.text.contains("Docs") && !$0.text.contains("© 2026") && $0.text.contains("Axes") }, true)
check("dom: garbage", DOMTree.parse(Data("[]".utf8)) == nil, true)

// Local API: HTTP parsing and who may call it.
let rawReq = "POST /v1/speak?x=1 HTTP/1.1\r\nHost: 127.0.0.1:47823\r\nAuthorization: Bearer abc\r\nContent-Length: 14\r\n\r\n{\"text\":\"hey\"}"
if case .complete(let r) = LocalHTTP.parse(Data(rawReq.utf8)) {
    check("api: request parsed", [r.method, r.path, r.query["x"] ?? "", r.json?["text"] as? String ?? ""], ["POST", "/v1/speak", "1", "hey"])
    check("api: right token passes", LocalHTTP.refusal(r, token: "abc", port: 47823) == nil, true)
    check("api: wrong token refused", LocalHTTP.refusal(r, token: "abd", port: 47823)?.status, 401)
    var fromPage = r; fromPage.headers["origin"] = "https://evil.example"
    check("api: web pages refused", LocalHTTP.refusal(fromPage, token: "abc", port: 47823)?.status, 403)
    var rebound = r; rebound.headers["host"] = "evil.example:47823"
    check("api: other hosts refused (DNS rebinding)", LocalHTTP.refusal(rebound, token: "abc", port: 47823)?.status, 403)
    check("api: empty token never passes", LocalHTTP.refusal(r, token: "", port: 47823)?.status, 401)
} else { check("api: request parsed", false, true) }
check("api: waits for the body", LocalHTTP.parse(Data(String(rawReq.dropLast(4)).utf8)), .needMore)
check("api: garbage", LocalHTTP.parse(Data("hello\r\n\r\n".utf8)), .invalid)
check("api: huge body refused", LocalHTTP.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)), .invalid)
check("api: response", String(decoding: LocalHTTP.response(200, ["ok": true]), as: UTF8.self).hasSuffix("Content-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}"), true)

// MARK: Formulas and CJK are skipped, like tables
check("formula: $$ block announced once", filter("Before.\n$$\nE = mc^2\n$$\nAfter."), "Before. Formula skipped. After.")
check("formula: one-line $$ and \\[ \\]", filter("A.\n$$x^2 + y^2$$\n\\[ a = b \\]\nB."), "A. Formula skipped. B.")
check("formula: LaTeX environment", filter("A.\n\\begin{align}\nx &= 1\n\\end{align}\nB."), "A. Formula skipped. B.")
check("formula: inline LaTeX becomes a word", filter("The energy is $E = mc^2$ in joules."), "The energy is formula in joules.")
check("formula: a lone variable stays", filter("Take $n$ samples."), "Take n samples.")
check("formula: money isn't maths", filter("It costs $5 and $10 later.").contains("formula"), false)
check("formula: Unicode maths line (PDF)", filter("Intro.\n\nx² + y² = r²\n\nOutro."), "Intro. Formula skipped. Outro.")
check("formula: sums and Greek", NonSpeech.isFormulaLine("f(x) = ∑ᵢ wᵢ xᵢ + b"), true)
check("formula: LaTeX line", NonSpeech.isFormulaLine("\\frac{a}{b} = \\sum_{i=1}^{n} x_i"), true)
check("formula: prose with a symbol isn't", NonSpeech.isFormulaLine("The learning rate α is small when the model is trained."), false)
check("formula: arrows in UI text aren't", [NonSpeech.isFormulaLine("→ Next"), NonSpeech.isFormulaLine("× Close")], [false, false])
check("formula: several in a row, one note", filter("A.\n\nx² = 4\n\ny² = 9\n\nB."), "A. Formula skipped. B.")
check("formula: table cells untouched", filter("| α | β |\n|---|---|\n| 1 | 2 |").contains("Formula"), false)
check("formula: announced in the page's language",
      SpeechPlanner.plan("A.\n$$\nx\n$$", options: ReadingOptions(language: "fr")).map(\.text), ["A.", "Formule ignorée."])
check("cjk: Japanese skipped", filter("東京は日本の首都です。"), "Japanese text skipped.")
check("cjk: Chinese skipped", filter("这是一段中文文字。"), "Chinese text skipped.")
check("cjk: Korean skipped", filter("한국어 문장입니다."), "Korean text skipped.")
check("cjk: a few characters in English are left out", filter("The word 東京 means eastern capital."), "The word means eastern capital.")
check("cjk: paragraphs in a row, one note", filter("English first.\n\n这是中文。\n\n还有中文。\n\nEnglish again."), "English first. Chinese text skipped. English again.")
let mathPage = WebNode(role: "AXGroup", subrole: "AXLandmarkMain", children: [
    WebNode(role: "AXHeading", level: 1, children: [WebNode(role: "AXStaticText", value: "Energy")]),
    WebNode(role: "AXGroup", children: [WebNode(role: "AXStaticText", value: "Mass and energy are related by "),
                                        WebNode(role: "AXGroup", subrole: "AXDocumentMath", children: [WebNode(role: "AXStaticText", value: "E=mc2")]),
                                        WebNode(role: "AXStaticText", value: " which Einstein found in 1905 while working at the patent office.")]),
    WebNode(role: "AXGroup", children: [WebNode(role: "AXGroup", classes: ["katex-display"], children: [WebNode(role: "AXStaticText", value: "∑ x = 1")])]),
    WebNode(role: "AXGroup", children: [WebNode(role: "AXStaticText", value: "The rest of the article explains what this means for nuclear power plants.")]),
])
let mathArticle = ArticleExtractor.extract(mathPage)
check("article: maths kept as LaTeX, inline and display",
      [mathArticle?.text.contains("related by $E=mc2$ which") ?? false, mathArticle?.text.contains("\n\n$$\n\\sum x = 1\n$$\n\n") ?? false],
      [true, true])
check("article: maths read as a word and a note",
      mathArticle.map { filter($0.text) }, "Energy. Mass and energy are related by formula which Einstein found in 1905 while working at the patent office. Formula skipped. The rest of the article explains what this means for nuclear power plants.")
let formulaBlocks = Skim.blocks(from: "Text here is about circles.\n\n$$\nx\n$$\n\nx² + y² = r²\n\n" + NonSpeech.displayFormula + "\n\nMore text.")
check("skim: formulas are blocks of their own", formulaBlocks.map(\.kind.rawValue), ["paragraph", "formula", "formula", "paragraph"])
let formulaSkim = Skim.assemble(formulaBlocks, picks: Skim.Picks(blocks: [0]), length: .detailed)
check("skim: formulas come with the passage before them", formulaSkim.passages.map(\.blocks), [[0, 1, 2]])
check("skim: a formula picked stands for its paragraph", Skim.picks(from: ["picks": [["block": 2]]], blocks: formulaBlocks)?.blocks, [3])
check("skim: note shows formulas as LaTeX", Skim.markdown(formulaSkim, title: "Circles", url: nil).contains("> $$\n> x^{2} + y^{2} = r^{2}\n> $$"), true)
check("skim: formulas aren't read", filter(formulaSkim.text), "Text here is about circles. Formula skipped.")

// MARK: Formulas in notes (Markdown LaTeX)
check("tex: Unicode maths to LaTeX", MathTeX.fromUnicode("x² + ∑ᵢ αᵢ ≤ 𝑦"), "x^{2} + \\sum_{i} \\alpha_{i} \\leq y")
check("tex: formula lines become $$ blocks in notes", MathTeX.markdown("Energy:\nE = mc²\nDone."), "Energy:\n$$\nE = mc^{2}\n$$\nDone.")
check("tex: LaTeX already there is kept", MathTeX.markdown("See $x^2$ and\n$$\n\\frac{a}{b}\n$$"), "See $x^2$ and\n$$\n\\frac{a}{b}\n$$")
check("tex: prose untouched", MathTeX.markdown("The rate α is small when training."), "The rate α is small when training.")
check("tex: Wikipedia's TeX alt text", MathTeX.latex(from: WebNode(role: "AXGroup", classes: ["mwe-math-element"], children: [
    WebNode(role: "AXImage", label: "{\\displaystyle E=mc^{2}}")])), "E=mc^{2}")
check("tex: MathML fraction and root", MathTeX.latex(from: WebNode(role: "AXGroup", subrole: "AXDocumentMath", children: [
    WebNode(role: "AXGroup", subrole: "AXMathFraction", children: [WebNode(role: "AXStaticText", value: "a"), WebNode(role: "AXStaticText", value: "b")]),
    WebNode(role: "AXStaticText", value: "+"),
    WebNode(role: "AXGroup", subrole: "AXMathSquareRoot", children: [WebNode(role: "AXStaticText", value: "x")])])), "\\frac{a}{b}+\\sqrt{x}")
check("tex: MathML superscript by position", MathTeX.latex(from: WebNode(role: "AXGroup", subrole: "AXMathSubscriptSuperscript", children: [
    WebNode(role: "AXStaticText", value: "x", frame: CGRect(x: 0, y: 10, width: 8, height: 12)),
    WebNode(role: "AXStaticText", value: "10", frame: CGRect(x: 8, y: 4, width: 10, height: 8))])), "x^{10}")
check("tex: inline LaTeX read as a word", filter("Then $x^2$ grows fast."), "Then formula grows fast.")

// MARK: Smart skim
let skimPage = """
# Basic concepts of flexbox

Flexbox is a one-dimensional layout method for arranging items in rows or columns. Items flex to fill additional space or shrink to fit into smaller spaces.

## The two axes

When working with flexbox you need to think in terms of two axes: the main axis and the cross axis. The main axis is defined by the flex-direction property, and the cross axis runs perpendicular to it.

- row
- column

```
.box { display: flex; }
```

| Value | Axis |
|---|---|
| row | horizontal |

## Alignment

Justify-content aligns items on the main axis while align-items works on the cross axis.
"""
let skimBlocks = Skim.blocks(from: skimPage)
check("skim: block kinds (code left out, list items apart)", skimBlocks.map(\.kind.rawValue),
      ["heading", "paragraph", "heading", "paragraph", "listItem", "listItem", "table", "heading", "paragraph"])
check("skim: heading level and plain text", [skimBlocks[2].level, skimBlocks[2].plain.count], [2, 12])
check("skim: heading glued to its text splits", Skim.blocks(from: "## Title\nBody text here.").map(\.kind.rawValue), ["heading", "paragraph"])
check("skim: long paragraph split into groups",
      Skim.blocks(from: String(repeating: "This sentence is part of a very long paragraph about layout. ", count: 60)).count > 1, true)
check("skim: prompt numbers blocks and marks headings",
      Skim.prompt(title: "T", blocks: skimBlocks, range: 0..<2), "Title: T\n\n[0] (heading) Basic concepts of flexbox\n[1] Flexbox is a one-dimensional layout method for arranging items in rows or columns. Items flex to fill additional space or shrink to fit into smaller spaces.\n")
let skimJSON: [String: Any] = ["summary": " How flexbox lays things out. ",
                               "picks": [["block": 3, "why": "the two axes"], ["block": 7, "why": "heading → next"],
                                         ["block": 99, "why": "not a block"], ["block": 3, "why": "again"], ["block": 1, "why": ""]]]
let skimPicks = Skim.picks(from: skimJSON, blocks: skimBlocks)
check("skim: picks validated (heading → block under it, unknown and repeats dropped)", skimPicks?.blocks, [3, 8, 1])
check("skim: summary trimmed, empty reasons dropped", [skimPicks?.summary ?? "", skimPicks?.why[1] ?? "-"], ["How flexbox lays things out.", "-"])
check("skim: picks outside the batch dropped", Skim.picks(from: skimJSON, blocks: skimBlocks, range: 0..<2)?.blocks, [1])
check("skim: nothing usable", Skim.picks(from: ["picks": []], blocks: skimBlocks) == nil, true)
let skimResult = Skim.assemble(skimBlocks, picks: Skim.Picks(blocks: [8, 1, 3, 4], why: [3: "the two axes"]), length: .detailed)
check("skim: passages in page order, neighbours joined", skimResult.passages.map(\.blocks), [[1], [3, 4], [8]])
check("skim: passages carry their section heading", skimResult.passages.map { $0.heading ?? "-" },
      ["Basic concepts of flexbox", "The two axes", "Alignment"])
check("skim: spoken text has each new heading once", skimResult.text.components(separatedBy: "## ").count - 1, 3)
check("skim: label", skimResult.label.hasPrefix("Skim · 3 passages, "), true)
let skimNote = Skim.markdown(skimResult, title: "Flexbox", url: "https://example.com/flex")
check("skim: note quotes passages under headings with the link",
      [skimNote.hasPrefix("# Skim: Flexbox\n\n<https://example.com/flex>\n"), skimNote.contains("## The two axes\n\n> When working"), skimNote.contains("*the two axes*")],
      [true, true, true])
let leadIn = Skim.blocks(from: "Intro paragraph with enough words to count here.\n\nThere are two axes:\n\n- the main axis\n- the cross axis\n\nAfter the list comes more text.")
check("skim: a lead-in brings its list", Skim.assemble(leadIn, picks: Skim.Picks(blocks: [1]), length: .detailed).passages.map(\.blocks), [[1, 2, 3]])
let budgetBlocks = (0..<40).map { _ in Skim.Block(kind: .paragraph, text: String(repeating: "word ", count: 50)) }
check("skim: budget grows with length", [Skim.Length.brief, .standard, .detailed].map { Skim.budget(for: budgetBlocks, length: $0).words }, [200, 400, 660])
let skimCapped = Skim.assemble(budgetBlocks, picks: Skim.Picks(blocks: Array(0..<40)), length: .brief)
check("skim: picks kept within 1.5× the budget", skimCapped.pickedWords <= 300, true)
check("skim: batches cover every block once", Skim.batches(budgetBlocks, maxCharacters: 1_000).reduce(0) { $0 + $1.count }, 40)
let heuristic = Skim.heuristicPicks(skimBlocks, title: "Basic concepts of flexbox", length: .standard)
check("skim: picker without a model picks body blocks only", !heuristic.blocks.isEmpty && heuristic.blocks.allSatisfy { skimBlocks[$0].kind != .heading }, true)
var wideAligner = TextAligner(source: "Intro words here. " + String(repeating: "filler text goes on and on ", count: 300) + "The main axis is defined by flex-direction.", window: .max)
var wideAligner2 = TextAligner(source: "Intro words here. " + String(repeating: "filler text goes on and on ", count: 300) + "The main axis is defined by flex-direction.", window: .max)
check("aligner: a wide window finds a first passage, then one far ahead (no overflow)",
      [wideAligner2.locate("Intro words here.") != nil, wideAligner2.locate("The main axis is defined by flex-direction.") != nil, wideAligner2.locate("Not on the page at all, really.") == nil],
      [true, true, true])
check("aligner: a wide window finds a passage far ahead", wideAligner.locate("The main axis is defined by flex-direction.") != nil, true)
var narrowAligner = TextAligner(source: "Intro words here. " + String(repeating: "filler text goes on and on ", count: 300) + "The main axis is defined by flex-direction.")
check("aligner: the default window stays near", narrowAligner.locate("The main axis is defined by flex-direction.") == nil, true)

// MARK: Notes — model and Markdown
let noteDate = Date(timeIntervalSince1970: 1_797_000_000)
let longNote = Note(raw: "## The two axes\nWhen working with flexbox you need to think in terms of two axes: the main axis and the cross axis, which matter a lot.",
                    filtered: "", appName: "Safari", windowTitle: "Flexbox — MDN", pageTitle: "Basic concepts of flexbox",
                    url: "https://developer.mozilla.org/flex", created: noteDate, tags: ["css", "layout"],
                    exchanges: [NoteExchange(question: "What is the cross axis?", answer: "The one at right angles to the main axis.")])
check("note: title drops heading marks", longNote.title, "The two axes")
check("note: long first line cut at a word", Note(raw: String(repeating: "word ", count: 30), filtered: "", appName: "x").title.hasSuffix("word…"), true)
check("note: source line prefers page title", longNote.sourceLine, "Safari · Basic concepts of flexbox")
check("note: heading is the page, else the first line", [longNote.heading, Note(raw: "Just text", filtered: "", appName: "x").heading], ["Basic concepts of flexbox", "Just text"])
check("note: tags parsed from a field", Note.parseTags("#CSS, layout  css,,grid"), ["css", "layout", "grid"])
let noteMD = NoteMarkdown.note(longNote)
check("note markdown: heading, link, tags, quote, Q&A",
      [noteMD.hasPrefix("## Basic concepts of flexbox\n\n*Safari · "), noteMD.contains("<https://developer.mozilla.org/flex>"),
       noteMD.contains("#css #layout"), noteMD.contains("> ## The two axes\n> When working"), noteMD.contains("**Q:** What is the cross axis?\n\nThe one at right angles")],
      [true, true, true, true, true])
check("note markdown: blank lines stay inside the quote", NoteMarkdown.quote("a\n\nb"), "> a\n>\n> b")
check("note markdown: document joins notes", NoteMarkdown.document([longNote, longNote]).components(separatedBy: "\n---\n").count, 2)

// MARK: Notes — SQLite store with FTS5
do {
    let store = try NoteStore.inMemory()
    var a = longNote
    let b = Note(raw: "Größe und Gewicht: über fünf Meter.", filtered: "", appName: "Preview", windowTitle: "paper.pdf",
                 created: noteDate.addingTimeInterval(60))
    let c = Note(raw: "Pinned but old thought about naïve résumé parsing.", filtered: "", appName: "Notes",
                 created: noteDate.addingTimeInterval(-600), pinned: true)
    try store.save(a); try store.save(b); try store.save(c)
    check("store: count", store.count, 3)
    check("store: pinned first, then newest", try store.all().map(\.appName), ["Notes", "Preview", "Safari"])
    check("store: round trip keeps every field", try store.note(id: a.id), a)
    check("store: prefix search", try store.search("flex").map(\.id), [a.id])
    check("store: search ignores accents", try store.search("uber funf").map(\.id), [b.id])
    check("store: search finds accented words typed plain", try store.search("naive resume").map(\.id), [c.id])
    check("store: search covers source, tags and answers", [try store.search("MDN").count, try store.search("layout").count, try store.search("right angles").count], [1, 1, 1])
    check("store: every word must match", try store.search("flex Preview").count, 0)
    check("store: FTS syntax can't break the query", try store.search("\"AND OR -( flex:").count >= 0, true)
    check("store: empty search lists all", try store.search("  ").count, 3)
    a.raw = "Changed text about grids."
    a.tags = ["grid"]
    try store.save(a)
    check("store: edit updates the search index", [try store.search("axes").map(\.id), try store.search("grids").map(\.id)], [[], [a.id]])
    check("store: edit keeps one row", store.count, 3)
    try store.delete(id: b.id)
    check("store: delete removes note and index entry", [store.count, try store.search("Größe").count], [2, 0])
    try store.save(b)
    check("store: undo by saving again", try store.search("Größe").map(\.id), [b.id])
} catch {
    failures += 1
    print("FAIL  note store threw: \(error)")
}
check("fts query quotes words as prefixes", NoteStore.ftsQuery("flex-box \"x\""), "\"flex\"* \"box\"* \"x\"*")
check("fts query of punctuation only", NoteStore.ftsQuery("-- !!"), nil)

// MARK: Ask Gemini — request and stream
let askBody = try! JSONSerialization.jsonObject(with: GeminiAsk.request(
    passage: "| a | b |\n|---|---|\n| 1 | 2 |", source: "Safari",
    history: [NoteExchange(question: "Q1", answer: "A1")], question: "Q2")) as! [String: Any]
let askContents = askBody["contents"] as! [[String: Any]]
let askTexts = askContents.map { (($0["parts"] as! [[String: Any]])[0]["text"] as! String) }
check("ask: turns alternate user/model", askContents.map { $0["role"] as! String }, ["user", "model", "user"])
check("ask: passage sent raw, once, with the first question",
      [askTexts[0].contains("| a | b |\n|---|---|"), askTexts[0].hasSuffix("Question: Q1"), askTexts[0].contains("(from Safari)"), askTexts[2] == "Q2"],
      [true, true, true, true])
func thinking(_ model: String) -> String? {
    let b = try! JSONSerialization.jsonObject(with: GeminiAsk.request(passage: "p", source: nil, history: [], question: "q", model: model)) as! [String: Any]
    return ((b["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String
}
check("ask: minimal thinking on Gemini 3 only", [thinking("gemini-3.5-flash-lite"), thinking("gemini-2.5-flash")], ["minimal", nil])
check("ask: system instruction set", (askBody["systemInstruction"] as? [String: Any]) != nil, true)
let hugeAsk = String(data: GeminiAsk.request(passage: String(repeating: "x", count: 70_000), source: nil, history: [], question: "q"), encoding: .utf8)!
check("ask: long passage cut with a note", hugeAsk.contains("passage cut here") && hugeAsk.count < 62_000, true)
check("ask: translate names the language", GeminiAsk.QuickPrompt.translate.question(language: "German").contains("into German"), true)
check("sse: text delta", GeminiAsk.parse(sseLine: #"data: {"candidates":[{"content":{"parts":[{"text":"Hel"},{"text":"lo"}],"role":"model"}}]}"#), [.text("Hello")])
check("sse: finished normally adds nothing", GeminiAsk.parse(sseLine: #"data: {"candidates":[{"content":{"parts":[{"text":"!"}]},"finishReason":"STOP"}]}"#), [.text("!")])
check("sse: cut off", GeminiAsk.parse(sseLine: #"data: {"candidates":[{"content":{"parts":[{"text":"x"}]},"finishReason":"MAX_TOKENS"}]}"#), [.text("x"), .stopped("MAX_TOKENS")])
check("sse: thoughts skipped", GeminiAsk.parse(sseLine: #"data: {"candidates":[{"content":{"parts":[{"text":"hmm","thought":true},{"text":"Yes"}]}}]}"#), [.text("Yes")])
check("sse: blocked prompt", GeminiAsk.parse(sseLine: #"data: {"promptFeedback":{"blockReason":"SAFETY"}}"#), [.stopped("SAFETY")])
check("sse: error event", GeminiAsk.parse(sseLine: #"data: {"error":{"code":429,"message":"Quota exceeded"}}"#), [.error("Quota exceeded")])
check("sse: other lines ignored", [GeminiAsk.parse(sseLine: ""), GeminiAsk.parse(sseLine: ": keep-alive"), GeminiAsk.parse(sseLine: "data: [DONE]")], [nil, nil, nil])
check("sse: stop reasons explained", GeminiAsk.describe(stop: "SAFETY").contains("safety"), true)


// MARK: PDF chapters
do {
    let e = { (t: String, l: Int, p: Int) in OutlineEntry(title: t, level: l, page: p) }
    let book = [e("Preface", 0, 2), e("Part I", 0, 10), e("Chapter 1", 1, 11), e("Chapter 2", 1, 40),
                e("1.1 Bits", 2, 12), e("Part II", 0, 200), e("Chapter 3", 1, 201), e("Index", 0, 380)]
    let cleanedBook = PDFChapters.cleaned(book, pageCount: 400)
    check("pdf: backwards entry dropped", cleanedBook.map(\.title), ["Preface", "Part I", "Chapter 1", "Chapter 2", "Part II", "Chapter 3", "Index"])
    check("pdf: parts on top read by chapter", PDFChapters.readingLevel(cleanedBook, pageCount: 400), 1)
    let paper = (0..<6).map { e("Section \($0)", 0, $0 * 2) } + [e("Sub", 1, 3)]
    check("pdf: paper reads by top-level section", PDFChapters.readingLevel(PDFChapters.cleaned(paper, pageCount: 12).sorted { $0.page < $1.page }, pageCount: 12), 0)
    let units = PDFChapters.units(cleanedBook, level: 1)
    check("pdf: units", units.count, 7)
    check("pdf: page 45 is in chapter 2", PDFChapters.unit(containingPage: 45, entries: cleanedBook, units: units).map { cleanedBook[units[$0]].title }, "Chapter 2")
    check("pdf: page before the first entry", PDFChapters.unit(containingPage: 0, entries: cleanedBook, units: units), 0)
    let nested = PDFChapters.cleaned([e("Methods", 0, 1), e("Data", 1, 1), e("Model", 1, 2), e("Deep", 2, 2), e("Results", 0, 4)], pageCount: 6)
    let nu = PDFChapters.units(nested, level: 0)
    check("pdf: sections one level down", PDFChapters.sections(ofUnit: 0, entries: nested, units: nu).map { nested[$0].title }, ["Data", "Model"])
    check("pdf: levels made relative", PDFChapters.cleaned([e("A", 1, 0), e("B", 2, 1)], pageCount: 3).map(\.level), [0, 1])

    let pages = ["Title page", "Contents\n1 Intro", "CHAPTER 1\nThe Beginning\nIt was a dark night.", "more text\n7",
                 "Chapter Two\nThe Middle\nThen came day."]
    check("pdf: chapters found in text", PDFChapters.detect(pages: pages).map(\.title), ["CHAPTER 1: The Beginning", "Chapter Two: The Middle"])
    check("pdf: one match is not chapters", PDFChapters.detect(pages: Array(pages.prefix(4))).count, 0)
    check("pdf: running heads repeat no chapter", PDFChapters.detect(pages: ["SECTION 1 – BASIS\nText.", "SECTION 1 – BASIS CONTINUED\nMore.", "SECTION 2 – DISCONTINUED OPERATIONS\nText."]).map(\.page), [0, 2])
    check("pdf: numbering must start near one", PDFChapters.detect(pages: ["Capítulo III – A\nx", "Capítulo VI – B\ny"]).count, 0)
    check("pdf: the commoner heading kind wins", PDFChapters.detect(pages: ["Part 1\nx", "Chapter 1\ny", "Chapter 2\nz", "Chapter 3\nw"]).map(\.page), [1, 2, 3])

    let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"]
    let runPages = (1...6).map { "THE ART OF CODE    \($0 * 2)\nBody text \(words[$0 - 1]).\nMore about \(words[6 - $0]).\n\($0 * 2 + 100)" }
    let heads = PDFChapters.runningHeads(pages: runPages)
    check("pdf: running head found", heads.contains(PDFChapters.key("THE ART OF CODE")), true)
    check("pdf: running head and page number cleaned", PDFChapters.clean(runPages[0], heads: heads), "Body text alpha.\nMore about foxtrot.")
    check("pdf: \"continued\" head dropped", PDFChapters.clean("SECTION 5 – TAXATION CONTINUED\nText.", heads: PDFChapters.continuedHeads(titles: ["SECTION 5 – TAXATION"])), "Text.")
    check("pdf: body lines kept", PDFChapters.clean("THE ART OF CODE\nThe art of code is long.", heads: heads), "The art of code is long.")

    check("pdf: numbered heading dropped", PDFChapters.dropLeadingTitle("3 Model Architecture\nMost models are", title: "Model Architecture"), "Most models are")
    check("pdf: two-line heading dropped", PDFChapters.dropLeadingTitle("Chapter 3\nThe Title\n\nIt begins.", title: "Chapter 3: The Title"), "It begins.")
    check("pdf: chapter line over title", PDFChapters.dropLeadingTitle("CHAPTER 3\nThe Title\nIt begins.", title: "The Title"), "It begins.")
    check("pdf: unrelated first line kept", PDFChapters.dropLeadingTitle("We begin here.\nMore.", title: "Results"), "We begin here.\nMore.")
    check("pdf: partial match kept", PDFChapters.dropLeadingTitle("The\nrest of it", title: "The Long Title Here"), "The\nrest of it")
}

// Practice: specs on paper.
var pySpec = PracticeSpec(
    language: .python, concept: "pandas · groupby", aliases: ["group by"], area: "pandas", definition: "d", function: "totals", title: "Sales per region",
    task: "Add up the amounts for every region.", setup: "SCALE = 1", starter: "def totals(rows):\n    return {}\n",
    reference: "def totals(rows):\n    out = {}\n    for k, v in rows:\n        out[k] = out.get(k, 0) + v\n    return out\n",
    tests: [.init(name: "two regions", call: "totals([('n', 1), ('s', 2), ('n', 3)])", expected: "{'n': 4, 's': 2}", hidden: false),
            .init(name: "one region", call: "totals([('n', 1.1), ('n', 2.2)])", expected: "{'n': 3.3}", hidden: false),
            .init(name: "nothing", call: "totals([])", expected: "{}", hidden: false),
            .init(name: "negative", call: "totals([('n', -1), ('n', 1)])", expected: "{'n': 0}", hidden: true),
            .init(name: "bad input", call: "raises(lambda: totals(3))", expected: "'TypeError'", hidden: true)],
    randomCase: "def random_case(rng):\n    return ([(rng.choice('abc'), rng.randint(0, 9)) for _ in range(20)],)",
    hints: ["a", "b", "c"], blanks: ["out.get(k, 0)"], bugs: [.init(find: "out.get(k, 0) + v", replace: "v", mistake: "Keeps only the last amount.")],
    explanation: "e", elaboration: .init(question: "q", keyPoints: ["k"]), difficulty: 1)
check("spec: fine on paper", pySpec.problems, [])
check("spec: blank and bug applied", [pySpec.blanked(0)?.contains("out[k] = ____ + v"), pySpec.withBug(0)?.contains("out[k] = v\n")], [true, true])
var leaky = pySpec; leaky.title = "Group by region"; leaky.function = "groupby_region"
check("spec: the tool's name is a leak, the library's isn't", leaky.leaks, [.init(place: "the title", word: "group by"), .init(place: "the function name", word: "groupby")])
var importing = pySpec; importing.starter = "from itertools import groupby\n" + pySpec.starter
check("spec: an import in the starter is a leak", importing.leaks, [.init(place: "the starter code", word: "groupby")])
var ordinary = pySpec; ordinary.aliases = ["queue", "wait group", "total"]; ordinary.reference = "total = 0\nsync.WaitGroup()"
ordinary.title = "A total for every queue and wait group"
check("spec: an alias is a leak only when the solution uses it", ordinary.leaks, [.init(place: "the title", word: "wait group")])
var ambiguous = pySpec; ambiguous.blanks = ["out"]
check("spec: a blank that appears twice is no blank", ambiguous.problems.count, 1)
check("spec: not codeable", { () -> String? in if case .notCodeable(let why)? = PracticeWriter.parse(json: Data(#"{"codeable":false,"reason":"History."}"#.utf8)) { return why }; return nil }(), "History.")
let specJSON = { let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; return try! e.encode(pySpec) }()
check("spec: reads the model's JSON", { () -> Bool in if case .spec(let s)? = PracticeWriter.parse(json: specJSON) { return s == pySpec }; return false }(), true)

var goSpec = pySpec
goSpec.language = .go; goSpec.function = "Totals"; goSpec.setup = "type Sale struct { Region string; Amount float64 }"
goSpec.starter = "func Totals(rows []Sale) map[string]float64 {\n\treturn nil\n}"
goSpec.reference = "func Totals(rows []Sale) map[string]float64 {\n\tout := map[string]float64{}\n\tfor _, r := range rows {\n\t\tout[r.Region] += r.Amount\n\t}\n\treturn out\n}"
goSpec.tests = [.init(name: "two \"regions\"", call: "Totals([]Sale{{\"n\", 1}, {\"s\", 2}, {\"n\", 3}})", expected: "map[string]float64{\"n\": 4, \"s\": 2}", hidden: false),
                .init(name: "decimals", call: "Totals([]Sale{{\"n\", 1.1}, {\"n\", 2.2}})[\"n\"]", expected: "3.3", hidden: false),
                .init(name: "nothing", call: "Totals(nil)", expected: "map[string]float64{}", hidden: false),
                .init(name: "count", call: "len(Totals([]Sale{{\"n\", 1}}))", expected: "1", hidden: true),
                .init(name: "text", call: "strings.ToUpper(fmt.Sprint(Totals([]Sale{{\"n\", 1}})))", expected: "\"MAP[N:1]\"", hidden: true)]
goSpec.randomCase = "func randomCase(r *rand.Rand) []Sale {\n\tvar s []Sale\n\tfor i := 0; i < 20; i++ {\n\t\ts = append(s, Sale{string(rune('a' + r.Intn(3))), r.Float64()})\n\t}\n\treturn s\n}"
goSpec.bugs = [.init(find: "+= r.Amount", replace: "= r.Amount", mistake: "Keeps only the last amount.")]
goSpec.blanks = ["out[r.Region] += r.Amount"]

// Practice: running answers. Needs `HoverRead --practice-setup` and Go; skipped without them.
struct RunnerFixture { var runner: PracticeRunner; var spec: PracticeSpec; var answers: [String: String] }
let goBody = { (s: String) in "func Totals(rows []Sale) map[string]float64 {\n\(s)\n\treturn nil\n}" }
for f in [RunnerFixture(runner: PythonRunner(), spec: pySpec, answers: [
    "build": "def totals(rows):\n    return {\n", "line": "def totals(rows):\n    x = 1\n    return rows[99]\n", "loop": "def totals(rows):\n    while True: pass\n",
    "noise": "def totals(rows):\n    print('x' * 100_000)\n    return {}\n", "memory": "def totals(rows):\n    return [bytearray(50_000_000) for _ in range(60)]\n",
    "exit": "import os\ndef totals(rows):\n    os._exit(0)\n",
    "network": "import socket\ndef totals(rows):\n    socket.create_connection(('1.1.1.1', 443), 2)\n",
    "files": "import os\ndef totals(rows):\n    return os.listdir('\(NSHomeDirectory())')\n",
    "write": "def totals(rows):\n    open('\(NSTemporaryDirectory())hoverread-probe', 'w')\n",
    "program": "import subprocess\ndef totals(rows):\n    subprocess.run(['/bin/ls'])\n"]),
          RunnerFixture(runner: GoRunner(), spec: goSpec, answers: [
    "build": goBody("\tx := 1"), "line": goBody("\n\t_ = rows[99]"), "loop": goBody("\tfor {\n\t}"),
    "noise": goBody("\tfmt.Println(strings.Repeat(\"x\", 100_000))"), "memory": goBody("\tvar all [][]byte\n\tfor i := 0; i < 60; i++ {\n\t\tb := make([]byte, 50_000_000)\n\t\tfor j := range b {\n\t\t\tb[j] = 1\n\t\t}\n\t\tall = append(all, b)\n\t}\n\tfmt.Println(len(all))"),
    "exit": goBody("\tos.Exit(0)"),
    "network": "import \"net\"\n" + goBody("\tif _, err := net.Dial(\"tcp\", \"1.1.1.1:443\"); err != nil {\n\t\tpanic(err)\n\t}"),
    "files": goBody("\tif _, err := os.ReadDir(\"\(NSHomeDirectory())\"); err != nil {\n\t\tpanic(err)\n\t}"),
    "write": goBody("\tif err := os.WriteFile(\"\(NSTemporaryDirectory())hoverread-probe\", nil, 0o600); err != nil {\n\t\tpanic(err)\n\t}"),
    "program": goBody("\tif _, err := os.StartProcess(\"/bin/ls\", nil, &os.ProcAttr{}); err != nil {\n\t\tpanic(err)\n\t}")])] {
    let name = f.runner.language.name
    if let missing = f.runner.missing { print("skipped \(name) runner checks: \(missing)"); continue }
    let run = { (answer: String) in try! f.runner.run(f.spec, answer: answer, seeds: [1, 2]) }
    let good = run(f.spec.reference)
    check("\(name): right answer passes", good.passed, true)
    if !good.passed { print(good) }
    check("\(name): all tests and random cases ran", good.tests.count, 7)
    let empty = run(f.spec.starter)
    check("\(name): starter runs and fails", [empty.ran, empty.passed], [true, false])
    let spoiled = run(f.spec.withBug(0)!)
    check("\(name): bug caught, by tests and random data", [spoiled.tests.first?.passed, spoiled.tests.last?.passed], [false, false])
    check("\(name): verifier accepts the spec", (try? SpecVerifier.check(f.spec, with: f.runner)).map { [$0.problems.joined(), "\($0.goodBugs)"] }, ["", "[0]"])
    var wrong = f.spec; wrong.tests[0].expected = f.runner.language == .go ? "map[string]float64{\"n\": 5}" : "{'n': 5}"
    check("\(name): verifier catches a wrong expected value", (try? SpecVerifier.check(wrong, with: f.runner))?.problems.first?.contains("but expected is") == true, true)
    let build = run(f.answers["build"]!)
    check("\(name): build error has its line", [build.buildErrors.first?.part, build.buildErrors.first?.line.map(String.init)], ["answer", "2"])
    let line = run(f.answers["line"]!).tests.first
    check("\(name): runtime error has its line", [line?.error != nil, line?.line == 3], [true, true])
    check("\(name): endless loop stopped", run(f.answers["loop"]!).stop, .timeout)
    check("\(name): output cut", run(f.answers["noise"]!).stdout.count < 21_000, true)
    check("\(name): too much memory stopped", run(f.answers["memory"]!).stop, .memory)
    check("\(name): early exit isn't a pass", [run(f.answers["exit"]!).stop == .crashed, run(f.answers["exit"]!).passed], [true, false])
    for what in ["network", "files", "write", "program"] {
        let r = run(f.answers[what]!)
        let blocked = r.tests.first?.error?.lowercased().contains("not permitted") == true
        check("\(name): \(what) blocked", blocked, true)
        if !blocked { print(r) }
    }
}

if GoRunner().missing == nil {
    var typed = goSpec; typed.blanks = ["t.add(r)"] // the answer and the reference both declare a type with the same name
    typed.reference = "type table struct{ m map[string]float64 }\n\nfunc (t table) add(r Sale) { t.m[r.Region] += r.Amount }\n\n"
        + "func Totals(rows []Sale) map[string]float64 {\n\tt := table{m: map[string]float64{}} // a table\n\tfor _, r := range rows {\n\t\tt.add(r)\n\t}\n\t_ = \"table\"\n\treturn t.m\n}"
    check("Go: a reference may declare types", (try? SpecVerifier.check(typed, with: GoRunner()))?.problems, [])
    var unquoted = goSpec; unquoted.tests[4].expected = "MAP[N:1]: yes"
    let said = (try? SpecVerifier.check(unquoted, with: GoRunner()))?.problems ?? []
    check("Go: a test that doesn't compile is named", [said.count, said.filter { $0.hasPrefix("Test “text”") }.count], [1, 1])
}

// MARK: Practice M1: attempts, schedule, concept use, teacher, detector

do {
    let cal = Calendar(identifier: .gregorian)
    let day1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!
    func run(_ p: Int, of t: Int = 6) -> PracticeAttempt.Run { .init(at: day1, passed: p, total: t, broke: false) }

    var a = PracticeAttempt(startedAt: day1, kind: .scratch, seeds: [1])
    check("practice: help is locked before a try", a.helpUnlocked, false)
    a.plan = "I have no idea"
    check("practice: a line of what you'd try unlocks help", a.helpUnlocked, true)
    a = PracticeAttempt(startedAt: day1, kind: .scratch, seeds: [1]); a.runs = [run(6)]
    check("practice: passing on the first run scores 1", a.computedScore, 1)
    a.runs = [run(3), run(6)]
    check("practice: passing later scores 0.75", a.computedScore, 0.75)
    a.hints = 2
    check("practice: each hint takes 20%", (a.computedScore * 100).rounded(), 45)
    a.runs = [run(3)]; a.hints = 0
    check("practice: unsolved scores the first run's share", a.computedScore, 0.5)
    a.runs = [run(6)]; a.shownSolution = true
    check("practice: a shown solution scores 0 and isn't solved", [a.computedScore, a.solved ? 1 : 0], [0, 0])

    var ex = PracticeExercise(createdAt: day1, passage: "p")
    ex.spec = goSpec; ex.state = .ready
    check("practice: a new exercise is due", ex.isDue(at: day1), true)
    var first = ex.newAttempt(at: day1)
    check("practice: the first meeting is from scratch, starting from the starter", [first.kind == .scratch, ex.startingCode(for: first) == goSpec.starter], [true, true])
    first.runs = [run(2), run(2)]
    let o1 = ex.finish(first, at: day1.addingTimeInterval(600), calendar: cal)
    let tomorrow = cal.date(from: DateComponents(year: 2026, month: 12, day: 19))!
    check("practice: the first day is logged, not scheduled, and due tomorrow", [o1 == .firstDay(due: tomorrow), ex.attempts[0].scheduled, ex.isDue(at: day1.addingTimeInterval(3600))], [true, false, false])
    ex.goodBlanks = [0]
    check("practice: an unsolved try comes back as completion", ex.nextKind, .completion)
    let second = ex.newAttempt(at: day1)
    check("practice: completion starts from the blanked reference, with new data", [ex.startingCode(for: second).contains(PracticeSpec.blankMark), second.seeds != first.seeds], [true, true])

    let day2 = day1.addingTimeInterval(86_400)
    var b = ex.newAttempt(at: day2, kind: .scratch); b.runs = [run(6)]
    if case .scheduled(let due, let score) = ex.finish(b, at: day2, calendar: cal) {
        check("practice: the next day counts", [score, due > day2.addingTimeInterval(86_400) ? 1 : 0], [1, 1])
    } else { check("practice: the next day counts", false, true) }
    var c = ex.newAttempt(at: day2.addingTimeInterval(3600), kind: .scratch); c.runs = [run(6)]
    if case .tooSoon = ex.finish(c, at: day2.addingTimeInterval(3600), calendar: cal) { check("practice: an hour later is too soon", true, true) }
    else { check("practice: an hour later is too soon", false, true) }

    var sure = ex; var sw = sure.newAttempt(at: day2.addingTimeInterval(5 * 86_400), kind: .scratch)
    sw.confidence = .sure; sw.runs = [run(1), run(6)]
    var unsure = ex; var uw = sw; uw.confidence = .fairlySure
    sure.finish(sw, at: sw.startedAt, calendar: cal); unsure.finish(uw, at: uw.startedAt, calendar: cal)
    check("practice: sure but wrong comes back sooner", [sw.sureButWrong, sure.schedule!.due < unsure.schedule!.due], [true, true])

    var wg = goSpec; wg.blanks = ["wg.Add(1)", "defer wg.Done()"]; wg.function = "TotalBytes"
    check("practice: key names come from the blanks", wg.keyNames(blanks: [0, 1]), ["Add", "defer"])
    check("practice: a loop without the concept is noticed", wg.usesConcept("for _, u := range urls { total += fetch(u) } // wg.Add", blanks: [0]), false)
    check("practice: using it is seen", wg.usesConcept("wg.Add(len(urls))", blanks: [0]), true)
    check("practice: nothing to look for gives no verdict", goSpec.usesConcept("x", blanks: [0]), nil)
    var gb = pySpec; gb.blanks = ["df.groupby(\"region\")[\"sales\"].sum()"]
    check("practice: pandas calls are key names", gb.keyNames(blanks: [0]), ["groupby"])

    let line = "        out[k] = out.get(k, 0) + v"
    check("teacher: a line of the reference is refused", PracticeTeacher.guarded("Try this:\n" + line, spec: pySpec, solved: false, learnerSaid: ""), PracticeTeacher.refusal)
    check("teacher: the tool isn't named before solving", PracticeTeacher.guarded("You could use groupby here.", spec: pySpec, solved: false, learnerSaid: "how do I sum?"), PracticeTeacher.refusal)
    check("teacher: unless the learner named it", PracticeTeacher.guarded("Group by splits rows into groups.", spec: pySpec, solved: false, learnerSaid: "what is group by?"), "Group by splits rows into groups.")
    check("teacher: plain explanations pass", PracticeTeacher.guarded("A dictionary maps keys to values.", spec: pySpec, solved: false, learnerSaid: ""), "A dictionary maps keys to values.")
    let body = String(decoding: PracticeTeacher.request(spec: pySpec, history: [.init(question: "q1", answer: "a1")], question: "q2", solved: false), as: UTF8.self)
    check("teacher: the request has the history, the rules and no reference", [body.contains("q1"), body.contains("Never give the answer"), body.contains("out.get(k, 0)")], [true, true, false])

    check("detector: prose isn't code", PracticeDetector.looksLikeCode("The weather was warm and the market was busy all morning, so we walked along the river until lunch and then went home."), false)
    check("detector: a pandas passage is", PracticeDetector.looksLikeCode("Use df.groupby(\"region\") to split the DataFrame into groups, then call .sum() on the result to aggregate each group into a single row per key."), true)
    check("detector: a docs site counts", PracticeDetector.looksLikeCode("A WaitGroup waits for a collection of goroutines to finish. The main goroutine calls Add to set the number to wait for.", url: "https://pkg.go.dev/sync"), true)
    check("detector: too short isn't", PracticeDetector.looksLikeCode("df.groupby(x).sum()"), false)
}

// MARK: Practice M2: ladder, activities, tracing, sessions, reflection, calibration

do {
    let cal = Calendar(identifier: .gregorian)
    let d0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!
    func day(_ n: Int) -> Date { d0.addingTimeInterval(Double(n) * 86_400) }
    func pass(_ ex: inout PracticeExercise, on d: Date, kind: ExerciseKind? = nil, ok: Bool = true) {
        var a = ex.newAttempt(at: d, kind: kind)
        if a.kind == .tracing { a.trace = TraceQuestion(call: "f()", options: ["1", "2"], answer: 0); a.choice = ok ? 0 : 1 }
        else { a.runs = [.init(at: d, passed: ok ? 6 : 2, total: 6, broke: false)] }
        ex.finish(a, at: d, calendar: cal)
    }
    var ex = PracticeExercise(createdAt: d0, passage: "p")
    ex.spec = goSpec; ex.state = .ready; ex.goodBugs = [0, 1]; ex.goodBlanks = [0]
    pass(&ex, on: d0)
    check("ladder: the first day doesn't move the level", ex.level, 0)
    pass(&ex, on: day(1)); pass(&ex, on: day(3))
    check("ladder: two successes on different days move up", [ex.level, ex.streak], [1, 0])
    check("ladder: level 1 alternates tracing and debugging", ex.nextKind, .tracing)
    pass(&ex, on: day(6))
    check("ladder: after tracing comes debugging", ex.nextKind, .debugging)
    let debug = ex.newAttempt(at: day(9))
    check("debugging starts from the reference with a bug in it", [debug.bug != nil, ex.startingCode(for: debug) == goSpec.withBug(debug.bug!)], [true, true])
    pass(&ex, on: day(9), ok: false)
    check("ladder: a failure moves down, and completion comes next", [ex.level == 0, ex.nextKind == .completion], [true, true])
    check("activities: each kind keeps its own schedule", Set(ex.activities.keys), [.scratch, .tracing, .debugging])

    var e2 = PracticeExercise(createdAt: d0, passage: "p"); e2.spec = goSpec; e2.state = .ready
    var first = e2.newAttempt(at: d0); first.runs = [.init(at: d0, passed: 6, total: 6, broke: false)]; first.elaborationScore = 0.8
    e2.finish(first, at: d0, calendar: cal)
    check("explain: the why-question gets its own schedule, due tomorrow", [e2.activities[.explain] != nil, e2.explainDue(at: day(1).addingTimeInterval(3600)), e2.explainDue(at: d0)], [true, true, false])
    var ask = e2.newAttempt(at: day(1), kind: .explain); ask.elaborationScore = 0.9
    let o = e2.finish(ask, at: day(1), calendar: cal)
    if case .scheduled = o { check("explain: answering it moves only its schedule", e2.schedule?.lastReview == nil, true) } else { check("explain: answering it moves only its schedule", false, true) }

    let q = TraceQuestion.make(calls: ["f(1)", "f(2)"], outputs: ["3", "5"], bugOutputs: [["3", "4"], ["9", "6"], [nil, "4"]], seed: 7)
    check("tracing: picks the call with the most wrong options", [q?.call, q.map { $0.options[$0.answer] }], ["f(2)", "5"])
    check("tracing: options are distinct", q.map { Set($0.options).count == $0.options.count }, true)
    check("tracing: no question without two wrong options", TraceQuestion.make(calls: ["f()"], outputs: ["1"], bugOutputs: [["1"], ["2"]], seed: 1), nil)

    func item(_ c: String, _ k: ExerciseKind = .scratch, area: String = "Go") -> SessionPlan.Item { .init(exercise: UUID(), kind: k, concept: c, area: area) }
    let due = [item("a"), item("a", .tracing), item("b"), item("c", .debugging), item("d", .explain)]
    let plan = SessionPlan.build(from: due, minutes: 30)
    check("session: recall without code comes first", plan.items.first?.kind, .explain)
    check("session: no two in a row share a concept", zip(plan.items, plan.items.dropFirst()).allSatisfy { $0.concept != $1.concept }, true)
    check("session: one item per exercise, and it fits the length", [plan.items.count <= due.count, plan.items.reduce(0) { $0 + $1.kind.minutes } <= 30], [true, true])
    check("session: a short session says why", SessionPlan.build(from: [item("a")], minutes: 20).note, "Only one concept is due, so this session is short.")
    let mixed = [item("p1", area: "pandas"), item("p2", .tracing, area: "pandas"), item("p3", .debugging, area: "pandas"), item("p4", area: "pandas"), item("g1", area: "Go"), item("g2", .tracing, area: "Go")]
    let focused = SessionPlan.build(from: mixed, minutes: 60, focus: "pandas").items
    check("session: a focus still mixes in one in three from elsewhere", focused.prefix(3).contains { $0.area != "pandas" }, true)

    var sure = PracticeAttempt(startedAt: d0, kind: .scratch, seeds: []); sure.confidence = .sure; sure.runs = [.init(at: d0, passed: 6, total: 6, broke: false)]
    var wrong = sure; wrong.runs = [.init(at: d0, passed: 1, total: 6, broke: false)]
    check("calibration: needs 10 answers", Calibration.lines(Array(repeating: sure, count: 9)), [])
    let lines = Calibration.lines(Array(repeating: sure, count: 7) + Array(repeating: wrong, count: 3))
    check("calibration: right out of total per level", lines.first.map(Calibration.sentence), "When you said Sure, you were right 7 of 10 times.")
    let refl = [PracticeReflection(date: d0, source: "practice", change: "Run earlier"), PracticeReflection(date: day(1), source: "practice")]
    check("reflection: the next session opens with the last change line", PracticeReflection.lastChange(refl), "Run earlier")
    let noted = PracticeReflection(date: d0, source: "practice", wentWell: "Traced well", change: "Run earlier", solved: 2, attempted: 3, helped: 1).noteText
    check("reflection: the note has the facts and only the answers given",
          [noted.hasPrefix("Practice session: solved 2 of 3, needed help on 1"), noted.contains("Traced well"), noted.contains("What didn't?")], [true, true, false])

    var old = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(e2)) as! [String: Any]
    for k in ["goodBugs", "level", "streak", "activities", "harderRequested"] { old.removeValue(forKey: k) }
    let back = try? JSONDecoder().decode(PracticeExercise.self, from: JSONSerialization.data(withJSONObject: old))
    check("files from M1 still load", back.map { [$0.level, $0.goodBugs.count, $0.attempts.count] }, [0, 0, 2])
    let mistake = String(decoding: PracticeMistake.request(spec: goSpec, code: "x", failures: "t: expected 1, got 2", model: "gemini-3.5-flash-lite"), as: UTF8.self)
    check("explain my mistake sends the code and failures, not the reference", [mistake.contains("expected 1, got 2"), mistake.contains("out[r.Region] += r.Amount")], [true, false])
}

// MARK: Blog posts (automatic skim)
do {
    let para = "This is a sentence in a long post that explains how the team moved a service and what they learned along the way. "
    let post = (0..<6).map { "## Part \($0)\n" + String(repeating: para, count: 6) }.joined(separator: "\n")
    func blog(_ url: String?, _ text: String = post) -> Bool { BlogDetector.check(url: url, title: nil, text: text).isBlog }
    check("blog: a dated post on a blog subdomain", blog("https://blog.example.com/2024/05/why-we-left-kubernetes"), true)
    check("blog: a Substack post", blog("https://someone.substack.com/p/notes-on-writing"), true)
    check("blog: a /blog/ slug on any site", blog("https://example.com/blog/how-we-cut-build-times-in-half"), true)
    check("blog: medium with a slug", blog("https://medium.com/@a/on-type-systems-and-tests-3f2a1b"), true)
    check("blog: home page is not a post", blog("https://blog.example.com/"), false)
    check("blog: listing pages are not posts", blog("https://example.com/blog/tag/python"), false)
    check("blog: search, mail and social are never posts",
          [blog("https://www.google.com/search?q=go"), blog("https://mail.google.com/mail/u/0"), blog("https://x.com/a/status/1"),
           blog("https://www.reddit.com/r/golang/comments/abc/some-long-thread-title")], [false, false, false, false])
    check("blog: a blog on a docs site", blog("https://go.dev/blog/range-functions"), true)
    check("blog: a month name in the date", BlogDetector.isDatedPath(["2024", "dec", "31", "llms-in-2024"]), true)
    check("blog: docs are not posts", blog("https://docs.python.org/3/tutorial/classes.html"), false)
    check("blog: a long page with a plain address isn't enough", blog("https://example.com/pricing"), false)
    check("blog: too short to be worth a skim", blog("https://blog.example.com/2024/05/short-note-here", String(repeating: para, count: 3)), false)
    check("blog: a post address with little text yet is worth a second look",
          BlogDetector.check(url: "https://blog.example.com/2024/05/loading-post-here", title: nil, text: "Loading").worthRetry, true)
    check("blog: not a web page", blog(nil), false)
    check("blog: a fragment doesn't make a new page", BlogDetector.pageAddress("https://a.com/p/x#part-2"), "https://a.com/p/x")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
