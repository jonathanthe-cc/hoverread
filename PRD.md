# HoverRead — Product Requirements Document

| | |
|---|---|
| Status | Draft v0.1 |
| Date | 2026-12-16 |
| Platform | macOS 15+ on Apple silicon |
| Repo | Public from day 1 |

## 1. Summary

HoverRead is a system-wide macOS menu bar app. When you highlight text in any app and hover over it, HoverRead offers three actions: **read it aloud** with a local TTS model, **add it to your notes**, or **ask Gemini** about it. Notes live in a sidebar that works as a brain-dump of everything you collected while reading.

Everything runs on the machine. The one exception is the Gemini request, which needs your own API key.

## 2. Goals and non-goals

### Goals
1. Detect highlighted text under the mouse pointer in any app that exposes text through macOS Accessibility.
2. Offer TTS, Add to Note and Ask Gemini from a floating action bar near the pointer and from the menu bar icon.
3. Speak text through a smart filter that drops table pipes, markup and symbols, so only real words are read.
4. Keep a searchable notes sidebar of saved passages.
5. Stay fully local: no telemetry, no accounts, no cloud storage. Only Gemini calls leave the machine.

### Non-goals (v1)
- Windows or Linux builds.
- Syncing notes between devices.
- OCR of text inside images or video (later, see §11).
- A Mac App Store build (sandboxed apps can't read other apps through Accessibility).

## 3. Users and core scenarios

The primary user reads a lot on screen (docs, PDFs, web articles, chat, code reviews) and wants to listen, capture and question passages without switching apps.

| # | Scenario | Expected result |
|---|---|---|
| S1 | Highlight a paragraph in Safari, hover over it | Action bar appears within 400 ms of the pointer resting on the selection |
| S2 | Click **Speak** | Audio starts in under 300 ms; the text is filtered first |
| S3 | Highlight a Markdown table, click **Speak** | Pipes and `|---|` rows are skipped; cells are read as a list |
| S4 | Click **Add to Note** | Passage is saved with source app, window title and time; a short confirmation shows |
| S5 | Click **Ask Gemini** | A prompt field opens with the passage attached; the answer streams into a panel and can be saved to notes |
| S6 | Open the notes sidebar | All saved passages, newest first, searchable, exportable to Markdown |

## 4. Feasibility check (done 2026-12-16)

The target TTS model is [gradium/phonon-40m-multilingual](https://huggingface.co/gradium/phonon-40m-multilingual).

| Question | Answer |
|---|---|
| Is Apple silicon supported? | Yes. The `ptts` runtime (Rust, no PyTorch) ships macOS Apple silicon builds, a Swift package (macOS 15+, Apple silicon), a Core ML path and a Metal device option. |
| Tested on this MacBook? | Yes: Apple M2, 8 GB RAM. `ptts` with `--quant q8` produced 4.8 s of 24 kHz speech in 0.27 s wall time (about 18x real time) on CPU. |
| Model size | ~40M parameters (50.5M including the codec). `model.q8.gguf` is 71 MB; the full download is 246 MB. |
| Languages | English, French, German, Spanish, Portuguese. |
| Output | 24 kHz mono, streamable in chunks (first audio in ~7 ms per Gradium's benchmark). |
| Voices | Built-in default voice plus about 100 catalog voices in `gradium/phonon-voices`. |
| Access | Gated on Hugging Face. Accept the terms on the model page, then sign in with `hf auth login`. |
| License | Weights: **CC BY-NC 4.0** (non-commercial). Runtime code: MIT or Apache-2.0. |

**Consequences for the product**
- Model weights are **never committed** to this public repo. They are downloaded on first run into `~/Library/Application Support/HoverRead/models/` (or `./models/` in development, which is git-ignored).
- HoverRead itself is open source, but any build that bundles or uses Phonon is non-commercial while that license applies. The README must say so.
- The TTS engine sits behind a protocol so another local model or `AVSpeechSynthesizer` can be swapped in (also the fallback if the model is missing).

## 5. Functional requirements

### 5.1 Selection detection (F1)

| ID | Requirement |
|---|---|
| F1.1 | Ask for Accessibility permission on first launch, with a screen explaining why and a button to System Settings. |
| F1.2 | Track the pointer with a low-cost global mouse-moved monitor (`NSEvent.addGlobalMonitorForEvents`). |
| F1.3 | When the pointer rests for a dwell time (default 350 ms, configurable), get the element under it with `AXUIElementCopyElementAtPosition`. |
| F1.4 | Read `kAXSelectedTextAttribute` and `kAXSelectedTextRangeAttribute`. Use `kAXBoundsForRangeParameterizedAttribute` to check that the pointer is **inside the selection's bounds** before showing anything. |
| F1.5 | If the app doesn't expose AX text (some Electron, Java or canvas apps), fall back to an **opt-in** clipboard capture: send ⌘C, read the pasteboard, then restore the previous pasteboard contents. This fallback only runs from the global hotkey, never on hover. |
| F1.6 | A global hotkey (default ⌥⌘R) acts on the current selection without hovering. |
| F1.6a | **Select All** (⌘A, or ⌃A where an app binds it to Select All) also triggers a read, with the same retries as mouse-up. It reads the frontmost app's focused element, since the pointer may be anywhere. Can be turned off in the menu. |
| F1.6b | **Read this page (⌃⌥A):** captures the page under the pointer (or the most visible page in the front window). Preview exposes one `AXPage` per PDF page; its AX text can come out in drawing order, so when the window's `AXDocument` is a PDF file the page text is read with PDFKit instead (reading order). Documents without pages give their visible text (text views: `AXVisibleCharacterRange`; web pages: static text inside the visible area). The bar shows "Page 2 of 5" / "Visible text". |
| F1.6c | **Article reading on web pages.** On a web page, ⌃⌥A reads the **section under the pointer**: from the heading above it to the next heading of the same or higher rank. With the pointer on the title, in a sidebar, or on a page without headings, it reads the whole article. **⌃⌥W** reads the **whole article** of the front page without selecting anything. Inside the main area, a content container (`prose`, `markdown-body`, `entry-content`, …) is preferred when the area also holds large page extras such as Hugging Face's dataset viewer. **Select All** on a web page outside a text field also reads the **whole article** instead of the raw selection; this can be turned off in the menu. The menu also has "Read article in front window". The reader copies the page's AX tree in one `AXUIElementCopyMultipleAttributeValues` call per node, bounded at 30,000 nodes and 4 s, and run off the main thread. It took about 0.15–0.3 s on MDN, CSS-Tricks and dev.to. `ArticleExtractor` (pure, unit-tested) then works in four steps. **(1) Root:** the `main` landmark, else the largest `AXDocumentArticle`, else the block holding most of the text. **(2) Drop:** navigation and search landmarks; the page-level banner, content-info and complementary landmarks (outside main/article only, because WebKit marks some in-article headers as banners and in-article asides are often notes); forms and fieldsets; dialogs; embedded web areas (iframes: ads, live demos); controls; and images. Elements are also dropped by DOM id/class/ARIA label. Comment, ad, sponsor, share, newsletter and cookie rules always apply. Navigation, sidebar, table-of-contents, related-posts and footer rules don't apply to a subtree holding the h1 or at least half the text. Small nested articles (related-post cards) are dropped too. **(3) Sections:** headings such as "Table of contents", "Leave a reply" and "12 comments" drop their whole section; "Comments", "Related posts" and "Subscribe" only do so in the second half of the page. **(4) Clean-up:** link-only lists and lines, empty interactive grids, empty sections, list markers and screen-reader hints like "(external)" are removed. Headings are taken from `AXHeading` (with level), list items from `AXList`, tables from `AXTable` (header row from `AXColumnHeaderUIElements`), and code blocks from `AXPreformattedStyleGroup` / multi-line `AXCodeStyleGroup`. `<summary>` headings are kept: Chromium exposes `<summary>` as a button. The output is written as Markdown-like text, so the reading plan (F3.6c) gives headings, lists and tables their pauses. The bar shows "Article · 1,355 words" or "Section · justify-content", and lists what was skipped. Chromium clamps off-screen frames to the viewport's edges, so the section is found by walking headings in document order up to the first one below the pointer. |
| F1.7 | Never show the action bar in secure text fields or password managers; keep a user-editable app blocklist. |
| F1.8 | Selection text is held only in memory until the user acts on it. |
| F1.9 | Read again at 0.3 s and 0.8 s after mouse-up if the first read finds nothing; Chromium-based apps and PDF views build their AX data lazily (found with SelectionProbe). |
| F1.10 | Climb up to 80 levels from the element under the pointer (deep web pages such as chat apps), stopping at the web area. |
| F1.11 | **Tables:** browsers return table selections with cells glued together. The reader finds the table(s) under the selection, reads their cells and inserts a tab between cells and a newline between rows (`TableBreaks`, unit-tested). The ⌘C fallback already returns this format. |
| F1.12 | Apps that share no text through AX (e.g. **Zed**, which draws its own UI) get the hotkey + ⌘C path; the action bar tells the user to press the hotkey instead of failing silently. |

### 5.2 Action bar and menu bar (F2)

| ID | Requirement |
|---|---|
| F2.1 | A small non-activating floating panel (`NSPanel`, `.nonactivatingPanel`) appears next to the selection with three buttons: **Speak**, **Add to Note**, **Ask Gemini**. It must not steal focus from the current app. |
| F2.2 | The panel hides when the pointer leaves the selection plus a margin, on Esc, or after 4 s of no interaction. |
| F2.3 | The menu bar icon (`MenuBarExtra`) offers the same three actions on the last detected selection, plus: Stop speaking, Open Notes, Pause hover detection, Settings, Quit. |
| F2.4 | While speaking, the menu bar icon shows a playing state; clicking it stops playback. |
| F2.5 | While listening, the bar has previous/next section (also **⌃⌥[** / **⌃⌥]**) and slower/faster. Sections are headings, or paragraphs when the text has none. Back restarts the current section, or goes to the one before if it has only just started or back was pressed in the last 5 s. A speed change re-synthesizes from the chunk being played. |
| F2.6 | **Clipboard mode:** without the Accessibility permission, ⌥⌘R and menu → *Read clipboard* read the clipboard's text, so the app is useful before permission is granted. |

### 5.3 Text-to-speech (F3)

| ID | Requirement |
|---|---|
| F3.1 | Use Phonon 40m multilingual through the `ptts` runtime. **v0.1:** the prebuilt `ptts` 0.9.0 binary (checksum-pinned, bundled in the app) runs once per sentence with the q8 GGUF weights and writes WAV to a pipe: ~0.3 s per sentence on an M2, model load included, offline (`HF_HUB_OFFLINE=1`). **Later:** the Swift package on the Neural Engine, which needs a Core ML export of the 40m model (requires a Rust toolchain). |
| F3.1a | Smart filter keeps a few symbols that change what a number means: `%` after a digit, currency before a digit, `.`/`,` inside numbers, apostrophes inside words, `&` → "and", digit–digit dash → "to". Strict mode keeps none. |
| F3.2 | Load the model once at launch and keep it warm (~100 MB of memory with q8 weights). |
| F3.3 | Stream audio chunks to `AVAudioEngine` so playback starts before synthesis ends. |
| F3.4 | Split long text into sentences and synthesize them in a queue; Stop cancels the queue at once. |
| F3.5 | Pick the language automatically with `NLLanguageRecognizer`, limited to en/fr/de/es/pt, with a manual override. |
| F3.6 | Settings: voice, speed, quantization (q8 default, q4k for lower memory), device (auto/cpu/metal). |
| F3.6a | **Voices:** 107 catalog voices (gradium/phonon-voices, Apache-2.0) for en/fr/de/es/pt, downloaded once and used offline. One voice per language, chosen automatically from the detected language. Switching: ‹ name › on the action bar steps through voices and re-reads at once; the name opens the full list; menu bar → Voices plays a sample on choice. |
| F3.6b | **Delivery:** Steady (temperature 0.3, fixed seed: identical every time), Natural (0.5, new seed per sentence; default), Expressive (0.75). **Speed:** `duration_delta` −0.3 / −0.15 / 0 / +0.15 (measured −22% to +10% duration; values above +0.15 add nothing). |
| F3.6c | **Reading plan.** Text is not spoken as one stream. `SpeechPlanner` splits it into segments: heading, paragraph, list item, table intro, table row, note. Each segment gets its own pause after it: heading 0.65 s, paragraph 0.5 s, list item 0.3 s (the last item gets 0.5 s), table row 0.35 s. **Pauses** (Short ×0.6, Normal, Long ×1.5) scales them. Headings are read a little slower and steadier. Short sentences are grouped into one synthesis call (up to 340 characters; the first is kept to 160 characters so sound starts fast). Between groups in a segment there is a 0.12 s gap. |
| F3.6d | **Tables.** *With headers* (default): "Table, 2 rows. Columns: Name, Age, City." then each row is read as "Ana: Age 31, City Lisbon." A header is a ruled first row, or a first row whose cells are all filled, not numeric and at most 5 words. *Row by row*: "Ana, 31, Lisbon." *Skip*: "Table skipped." Announcements are localized for en/fr/de/es/pt. Strict mode reads rows without announcements. |
| F3.6e | **Text repair** before filtering: remove citation marks like `[12]` and `[3–5]`; add the missing space in "end.Next", "a,b" and camelCase run-ons from PDFs or the AX tree, and between long words and digits ("page12"); rejoin words hyphenated across lines; turn ALL-CAPS lines into sentence case so they aren't read letter by letter; drop superscript footnote digits. Brackets and dashes become short pauses. Code blocks are announced ("Code block skipped.") and not read. **Formulas** are announced ("Formula skipped.") and not read, like code: `$$ … $$`, `\[ … \]` and `\begin{…} … \end{…}` blocks; whole lines that are maths (`NonSpeech.isFormulaLine`: LaTeX commands, or at least two signs of maths such as ∑, Greek or mathematical letters, `=`, super/subscripts, operators between terms, with at most two real words), found before NFKC folds ² and 𝑥 into plain letters; and on web pages MathML (`AXDocumentMath`) and KaTeX/MathJax/Wikipedia maths containers, as a block on its own line. Inline maths (`$…$`, `\(…\)`, inline web maths) is said as "formula"; a single plain token (`$n$`) is read as is; `$5 and $10` stays money. **Chinese, Japanese and Korean** text, which the voice can't speak, is announced ("Chinese text skipped.", by script: kana → Japanese, Hangul → Korean) when CJK makes up at least 40% of a segment (a CJK character counted as a word), else its CJK runs are left out. A run of the same note is said once. Notes are localized for en/fr/de/es/pt. **Formulas stay in notes.** Skipping is for the voice only. The article reader writes web maths into the captured text as LaTeX (`MathTeX.latex`: TeX the page carries, such as Wikipedia's `{\displaystyle …}` alt text or a TeX annotation; else built from WebKit/Chromium MathML subroles: `AXMathFraction` → `\frac`, `AXMathSquareRoot`/`AXMathRoot` → `\sqrt`, sub/superscripts by position, `AXMathTable` → `matrix`; else its text), inline as `$…$` and on its own lines as `$$ … $$`. Copy as Markdown, skim notes and saved lessons pass text through `MathTeX.markdown`, which turns maths lines from PDFs and plain text into `$$` blocks in LaTeX (Unicode → LaTeX: Greek and operators to commands, super/subscript runs to `^{…}`/`_{…}`, mathematical letters folded) and keeps LaTeX already there. Inline `$…$` follows Pandoc's rule (no space just inside the dollars, no digit after), so `$5 and $10` stays money. In smart skim a formula is a block of its own that isn't picked alone: it comes with the passage just before it (a pick of a formula stands for its paragraph), is skipped when read, and is shown as LaTeX in the note. The card writer on this Mac makes no cards from formulas. |
| F3.6f | **Audio shaping:** trim the model's leading and trailing silence on each chunk (keeping 30 ms and 60 ms), add an 8 ms fade in and out against clicks, then insert the planned pause as real silence. Pauses don't depend on the model. |
| F3.6g | **Reading marker.** While reading, a highlighter mark (soft yellow with an orange underline, one box per line) sits over the sentence being spoken in the app it came from. It moves sentence by sentence and follows the text if the page is scrolled. On web pages it also scrolls the page so the sentence stays in view (menu: "Scroll web pages to follow along"). The whole marker can be turned off ("Highlight what's being read"). How it works: (1) the audio player records where each chunk sits on the player node's sample clock, so the chunk playing and the position inside it are exact; sentences inside a chunk, and the word being said, are estimated by character share. (2) `TextAligner` (pure, unit-tested) matches each spoken sentence back to the captured text by words: case- and accent-folded, camelCase and letter–digit runs split, start found by a bigram, end by the nearest matching word, moving forward only. Announcements not in the source ("Table, 2 rows") keep the last place. Offsets are UTF-16, as the Accessibility API counts. (3) A `TextLocator` saved with each capture turns a range into screen rectangles. Native text views: `AXBoundsForRange` from the selection's start. Web pages: the static text nodes (the article's kept nodes, the visible text, or, for a selection, the nodes under it, collected when reading starts) with `AXBoundsForRange` on each node. That works in WebKit and Chromium, which also report true positions for off-screen text; a node that only returns a caret falls back to its frame. Multi-line ranges are split into lines using the first and last character. (4) A click-through, non-activating overlay window draws the marks. It shows only while the **source page** is on screen: the source app is in front, the text's window is that app's focused window, and the middle of the text's visible area hit-tests (on the app's own AX element, so HoverRead's windows don't get in the way) into the captured web area or text view. Another app, window or browser tab hides the marks; coming back shows them again (checked every 0.5 s and at once on app switches). A closed tab's web area answers `kAXErrorInvalidUIElement` and also hides them. Not available for ⌘C captures, PDF pages read through PDFKit, or the system-voice fallback. The action bar shows the sentence being read with the current word in the accent colour, plus a progress bar. |
| F3.6i | **Transcript mini player.** A floating, non-activating panel (top-right of the screen by default; moved and resized freely, frame remembered) shows the transcript of the reading in large type (20 pt default, 14–36 with A−/A+). One row per heading, paragraph, list item or table row; read rows fade, the sentence being read is full strength on a soft highlight with the current word in the accent colour; it scrolls to keep the current row about a third down, except while the pointer is over it. Clicking a row reads from there. Footer: stop / play again, progress, previous/next section, slower/faster. Header: save for review, copy as Markdown, close until the next reading. It stays a few seconds after the end, longer while hovered. Not shown for voice samples. Menu: "Show transcript in a mini player" (on by default). |
| F3.6j | **Smart skim (⌃⌥S, ✦ on the bar for selections of 200+ words, menu "Skim the page in front window").** Captures the front window's article (else the page or visible text under the pointer). `Skim` (pure, unit-tested) splits the text into blocks (headings, paragraphs, list items, tables; code left out; paragraphs over 1,400 characters split into sentence groups) and numbers them. A model picks blocks, most important first, with a few words on why, plus a one- or two-sentence summary; it answers with **block numbers**, never rewritten text, so every passage is the page's own words. Budget: a tenth, a fifth (default) or a third of the page's words (60–1,500 words, at most 30 blocks). Picks are validated (unknown numbers and repeats dropped, a heading stands for the block under it), blocks longer than the whole budget are skipped, the total is kept under 1.5× the budget, a lead-in ending in ":" brings the list or table under it, and neighbouring picks become one passage under its section heading. **Models:** Gemini (default; up to 90,000 characters in one request; sends the page text to Google), On this Mac (Apple Intelligence when available, else HoverRead's own picker: section openers, the page's lead and the paragraphs densest in key terms), Apple Intelligence (batches of about 5,000 characters, each picking its share, then one call for the summary; about 20–25 s for a 3,000-word page on an M2), or HoverRead's picker. If Gemini fails (no key, offline, quota), Apple Intelligence picks if available, else HoverRead's picker; the bar says why. **Result:** the passages are marked on the page in soft green (aligned with `TextAligner` looking through the whole text, kept until Esc, another reading, or menu "Clear skim highlights"), read aloud with the reading marker on top (menu: "Read the passages aloud when ready"), shown in the bar ("Skim · 6 passages, 540 of 2,867 words", summary below) and in the mini player with an "In short" line. Saving it makes a lesson keyed apart from the full article ("Skim" section); copying gives a Markdown note with the link, summary, and each passage quoted under its heading with the reason. |
| F3.6h | **Save as audio:** menu → *Save last reading as audio…* synthesizes the whole reading plan (same voice, delivery, pace and pauses) into a mono AAC .m4a at 64 kbps, with progress in the menu bar; it can be stopped. About 10× faster than real time on an M2. |
| F3.7 | Model manager: show model status, download with progress (asks for the user's Hugging Face sign-in because the model is gated), verify file hashes, delete. |
| F3.8 | If the model is missing or fails, fall back to `AVSpeechSynthesizer` and say so in the menu. |

### 5.4 Smart filter (F4)

The filter turns raw selected text into clean, speakable text. It runs before TTS and, optionally, before saving notes.

**Rules, in order**
1. **Normalize** Unicode (NFKC), unify line endings, and remove zero-width and control characters.
2. **Tables**: tab-separated rows from the reader (F1.11) are read as described in F3.6d. Also detect Markdown or ASCII tables (lines starting/ending with `|`, separator rows like `|---|:--:|`, box-drawing characters `│ ─ ┼ ┌ ┐`). Drop separator rows. Split each row on the pipes and read its cells joined with a pause (`, `), one row per sentence.
3. **Markup**: remove Markdown emphasis and heading markers (`* _ # > ~ \``), keep link text and drop URLs, and drop HTML tags.
4. **Code and noise**: collapse runs of symbols (`====`, `-----`, `•••`, `→`), list bullets and numbering prefixes like `1.` or `a)`.
5. **Alphanumeric-only consumption**: keep tokens made of Unicode letters and digits (so `é`, `ü`, `ñ` survive). Everything else is dropped, except that `. , ? ! ; :` become pause markers so speech keeps a natural rhythm.
6. **Whitespace**: collapse to single spaces and trim.

**Modes**
- *Smart* (default): rules 1–6.
- *Strict*: letters, digits and spaces only, no pause markers.
- *Off*: speak the text as selected.

**Examples**

| Input | Smart output |
|---|---|
| `\| Name \| Age \|`<br>`\|------\|-----\|`<br>`\| Ana \| 31 \|` | `Table, 1 row. Columns: Name, Age. Ana: Age 31.` |
| `**Note:** see [docs](https://x.io) → §4` | `Note: see docs 4` |
| `• item one ••• item two` | `item one item two` |

**Requirements**: F4.1 pure Swift with no network or model dependency; F4.2 covered by unit tests with a table of input/output fixtures; F4.3 processes 10,000 characters in under 5 ms; F4.4 the action bar's preview shows the reading plan, one segment per line (▸ heading, • list item, ▦ table).

### 5.5 Notes sidebar (F5)

| ID | Requirement |
|---|---|
| F5.1 | A notes window with a sidebar (`NavigationSplitView`): list of notes on the left, detail on the right. It can also dock as a narrow panel on the screen edge. |
| F5.2 | Each note stores: id, raw text, filtered text, source app name and bundle id, window title, URL if the browser exposes it through AX, created time, tags, and an optional Gemini Q&A. |
| F5.3 | Group by day and by source; full-text search (SQLite FTS5); tags; pin; edit; delete with undo. |
| F5.4 | "Speak note" and "Ask Gemini about note" from the sidebar. |
| F5.5 | Export one note, a selection or everything to Markdown; copy as Markdown. |
| F5.6 | Storage: SQLite (via GRDB) in `~/Library/Application Support/HoverRead/notes.sqlite`. No cloud sync. |

### 5.6 Ask Gemini (F6)

| ID | Requirement |
|---|---|
| F6.1 | The key is a Google AI Studio API key named **`GEMINI_API_KEY`**. Lookup order: (1) the `GEMINI_API_KEY` environment variable (for development and CLI runs), (2) the macOS **Keychain** item `GEMINI_API_KEY`, written by the Settings screen. Never stored in a file or the repo, never logged. Note: apps opened from Finder don't see variables set in `~/.zshrc`, so the Keychain is the normal path for the installed app. |
| F6.2 | Call the Gemini API (`POST https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent?alt=sse`, key sent in the `x-goog-api-key` header, never in the URL) with the selected passage as context and the user's question. Quick prompts: Explain, Summarize, Translate, Define. |
| F6.3 | Default model: **Gemini 3.5 Flash Lite** (model ID `gemini-3.5-flash-lite`, to be confirmed against the key's model list in M5). The model ID stays editable in Settings. |
| F6.3a | Gemini receives the **original** selected text, not the smart-filtered text, because the model understands tables and formatting. |
| F6.4 | The answer streams into a floating panel with Copy, Speak answer and Save to note. |
| F6.5 | Before the first call, show a one-time notice that the passage is sent to Google. |
| F6.6 | If there is no key or no network, the button explains why and links to Settings. |

### 5.6b Review (F8)
Spaced review of what you read: lessons per page or concept, flashcards (fill in the blank, multiple choice, own words), reminders with a soft chime. Full requirements: [docs/PRD-review.md](docs/PRD-review.md).

### 5.6c Local API and links (F9)
Off by default. Menu → *Local API → Allow local apps to control HoverRead* opens an HTTP listener on 127.0.0.1:47823. Every request needs `Authorization: Bearer <token>` (a random 192-bit token; menu → Copy token / Make a new token). Requests with an `Origin` header (from web pages) or a Host other than the loopback address are refused, so a site can't drive HoverRead through the browser. Endpoints: `GET /v1/status`, `POST /v1/speak {"text"}`, `POST /v1/stop`, `POST /v1/read-article`, `GET /v1/lessons`, `POST /v1/lessons {"url"} | {"text","title","url"}`. The `hoverread://` scheme (`speak?text=`, `stop`, `review`, `lesson?url=`, `read-clipboard`) works from Shortcuts' Open URL action.

### 5.7 Settings (F7)
General (launch at login, hover dwell time, hotkey, app blocklist), Speech (voice, speed, filter mode, model manager), Gemini (API key, model, quick prompts), Notes (storage location, export).

## 6. Non-functional requirements

| Area | Target |
|---|---|
| Privacy | No telemetry, analytics or crash upload. Network only for Gemini and the one-time model download. |
| Performance | Idle CPU < 1%; action bar ≤ 400 ms after dwell; first audio ≤ 300 ms after Speak. |
| Memory | ≤ 250 MB resident with the model loaded (must run well on an 8 GB M2). |
| Permissions | Accessibility only; Input Monitoring only if the user enables the clipboard fallback hotkey. |
| Accessibility | Action bar and notes are fully VoiceOver- and keyboard-operable. |
| Distribution | Signed and notarized DMG from GitHub Releases; not sandboxed (required for cross-app Accessibility). |
| Security | Keychain for secrets; no secrets in logs; secure fields ignored. |

## 7. Architecture

```
HoverRead.app (Swift 6, SwiftUI + AppKit)
├── App/                MenuBarExtra, Settings, onboarding
├── Selection/          PointerMonitor, AXSelectionReader, ClipboardFallback
├── UI/                 ActionBarPanel (NSPanel), GeminiPanel, NotesWindow
├── TextFilter/         SmartFilter (pure, tested)
├── Speech/             TTSEngine protocol
│     ├── PhononEngine      (ptts Swift package / bundled ptts binary)
│     └── SystemEngine      (AVSpeechSynthesizer fallback)
│   AudioPlayer (AVAudioEngine, streamed PCM), ModelManager
├── Notes/              NoteStore (GRDB + FTS5), MarkdownExporter
└── Gemini/             GeminiClient (URLSession streaming), KeychainStore
```

Data flow: pointer dwell → AX read → selection → action bar → (SmartFilter → PhononEngine → AudioPlayer) | NoteStore | GeminiClient.

## 8. Milestones

| Milestone | Scope | Done when |
|---|---|---|
| M0 Spike | Done: model downloaded and benchmarked on M2 | §4 table filled |
| M1 Skeleton | Menu bar app, permission onboarding, hotkey reads selection | Built (2026-12-16); validated first with SelectionProbe |
| M2 Hover | Dwell detection, bounds check, action bar | Built; awaiting hands-on test |
| M3 Speech | SmartFilter + PhononEngine + player + fallback | Built; 44 checks pass; first audio ~0.3 s on M2 |
| M4 Notes | NoteStore, sidebar, search, export | S4, S6 pass |
| M5 Gemini | Keychain, client, streaming panel, save to note | S5 passes |
| M5b Review | Lessons, flashcards, schedule, reminders, chime ([PRD](docs/PRD-review.md)) | Built 2026-12-16; awaiting hands-on use |
| M6 Release | Settings polish, signing, notarization, DMG, README | v0.1.0 tagged on GitHub |

## 9. Success metrics (measured locally, opt-in display only)
- Selection detected on hover in ≥ 90% of attempts across Safari, Chrome, Preview (PDF), Notes, Mail, VS Code.
- Median Speak-to-first-audio ≤ 300 ms on M2.
- Zero network requests other than Gemini and model download (checked with Little Snitch / `nettop` during QA).

## 10. Risks

| Risk | Mitigation |
|---|---|
| Some apps don't expose selection via AX (Electron, canvas editors, some PDF viewers) | Hotkey + opt-in clipboard fallback; maintain a compatibility table |
| Selection bounds unavailable, so hover can't be confirmed | Fall back to showing the bar near the pointer only after a hotkey or a mouse-up that ends a drag-select |
| CC BY-NC license limits commercial use | Keep weights out of the repo, download on demand, state the license clearly; TTS engine is swappable |
| Gated model download needs a Hugging Face account | Model manager walks the user through accepting terms and signing in; system voice fallback until done |
| Hover popups feel intrusive | Dwell time setting, pause toggle, per-app blocklist, hotkey-only mode |

## 11. Later
OCR for text in images (Vision framework), per-app voice profiles, native App Intents for Shortcuts (the local API and URL scheme cover it for now).

## 12. Open questions
1. Should notes save the raw text, the filtered text, or both by default? (Draft: both, show raw.)
2. Should table cells be read with header names ("Name: Ana, Age: 31")? (Draft: v2 option.)
3. Hover-to-show vs hotkey-only as the default mode for new users?
