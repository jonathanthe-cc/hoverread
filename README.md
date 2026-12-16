<img src="docs/icon.png" width="128" alt="HoverRead icon: a highlighted line of text turning into a sound wave">

# HoverRead

A local-first macOS menu bar app that reads text aloud from any app, and turns what you read into flashcards you actually review.

Highlight text anywhere (or rest the pointer on a highlight) and a small bar offers **Speak**. Speech is synthesized on your Mac with [Phonon 40m multilingual](https://huggingface.co/gradium/phonon-40m-multilingual). Articles you listen to become review lessons, scheduled with FSRS, that can be mirrored into Obsidian.

> Status: v0.2. Reading, review, Obsidian sync, audio export and the local API work. Notes sidebar and Ask Gemini are planned. See [PRD.md](PRD.md) and [docs/PRD-review.md](docs/PRD-review.md).

## Keys

| Key | What it does |
|---|---|
| Highlight, or hover a highlight | Shows the bar: Speak, voice ‹ › switcher, save for review, preview of what will be spoken |
| **⌥⌘R** | Read the selection now (falls back to ⌘C for apps like Zed). Without the Accessibility permission: read the clipboard |
| **⌃⌥A** | Read the page under the pointer in a PDF, or the section under the pointer on a web page |
| **⌃⌥W** | Read the whole article of the front web page, without menus, sidebars, ads, comments or page extras, and without selecting anything |
| **⌃⌥S** | Smart skim of the front page: a model picks the passages worth reading, marks them on the page and reads just those |
| **⌃⌥[** / **⌃⌥]** | While listening: previous / next section |
| **Esc** | Stop speaking, cancel a skim, clear skim highlights |

⌘A still works too, but the browser then highlights the whole page.

## Features

### Reading
- **Selection detection** in any app through the macOS Accessibility API. Without the permission HoverRead runs in **clipboard mode**: copy text, then press ⌥⌘R (or menu → Read clipboard).
- **On-device speech** in English, French, German, Spanish and Portuguese, with 107 voices, three deliveries (Steady, Natural, Expressive) and four speeds. Falls back to the system voice if the model is missing.
- **Article reading** on web pages: the page's accessibility tree (landmarks, headings, DOM classes) keeps the article and skips navigation, sidebars, ads, comments, related posts and cookie banners. The bar says what was skipped.
- **Structure-aware reading:** headings, paragraphs and lists get their own pauses; tables are announced with their columns and each row is read against its headers ("Ana: Age 31, City Lisbon"). Glued words, citation marks and ALL-CAPS lines are repaired. Code blocks, formulas (LaTeX `$$…$$`, maths lines from PDFs, MathML/KaTeX/MathJax on web pages) and Chinese, Japanese or Korean text are skipped with a short note ("Formula skipped.", "Japanese text skipped."), once per run; a formula inside a sentence is said as "formula", and a few CJK characters inside a Latin sentence are left out. Formulas are only skipped by the voice: notes keep them as Markdown LaTeX (`$…$` in a sentence, `$$ … $$` on their own lines), so they render in Obsidian, Typora or GitHub. Web maths is turned into LaTeX (Wikipedia's TeX, or built from MathML fractions, roots and scripts), and maths lines from PDFs are converted (x² + ∑ᵢ αᵢ → `x^{2} + \sum_{i} \alpha_{i}`). Smart filter: table pipes, markup and symbols are not read. Menu → **Tables**, **Pauses** and **Speech filter** to adjust.
- **Reading marker:** a highlighter follows the sentence being read in the app or web page it came from (scrolling web pages along), and the bar shows the sentence with the current word marked. It shows only on that page: switch to another app, window or browser tab and it hides; come back and it returns.
- **Transcript mini player:** a floating window, top-right until you move it, shows the text being read in large type, following along sentence by sentence (read text fades, the current word is marked). It stays put while you switch tabs or apps, so you don't lose your place. Click a paragraph to read from there; A−/A+ for size; buttons to save for review or copy as Markdown. Menu → *Show transcript in a mini player* turns it off.
- **Smart skim (⌃⌥S, or ✦ on the bar for long selections):** the page is split into numbered blocks and a model picks the ones worth reading for a quick summary, answering with block numbers so every passage is the page's own words. The passages are marked in green on the page, read aloud, shown in the mini player with a one-line summary, and can be saved as a lesson or copied as a Markdown note. Picked by **Gemini** by default (the page text is sent to Google; needs your key). Without a key, or if Gemini fails, **Apple Intelligence** on your Mac picks instead, else HoverRead's own picker (no model). For skims that never leave your Mac, choose *On this Mac* or *Apple Intelligence*. Menu → *Smart skim* for the model, the length (a tenth, a fifth or a third of the page) and whether to read aloud.
- **While listening:** previous/next section and slower/faster buttons in the bar. A speed change carries on from where you are.
- **Save as audio:** menu → *Save last reading as audio…* writes an .m4a with your voice and pauses, about 10× faster than real time on an M2.

### Review
- Every article you listen to (half of it, or 90 seconds), or passage you save with the cards button, becomes a **lesson**: fill-in-the-blank cards, multiple choice, one "in your own words" card, and a short summary.
- **FSRS scheduling** (the model Anki uses): lessons you remember well spread out to weeks and months; ones you forget come back within two days. A small reminder card and a soft two-note chime say when some are due (daytime only, and only while you're at the Mac).
- **Who writes the cards:** by default, HoverRead picks them from the page's own sentences on your Mac. You can opt in to **Gemini** (best cards; the page text is sent to Google) or **Apple Intelligence** (on device, macOS 26+, slower and sometimes wrong). The same model grades your own-words answers.
- Each card **links back to its sentence** on the page (`#:~:text=` links highlight it in Safari and Chromium browsers).
- **From your reading today:** Home shows a few passages from what you read, different each day.
- **Make a lesson from a link:** menu → *Make a lesson from a link…*. The page loads out of sight (no cookies or logins) and HoverRead takes the article.

### Obsidian and the knowledge graph
- Menu → **Obsidian → Sync lessons to an Obsidian vault…** writes one note per lesson into `HoverRead/` (front matter, summary, key points, cards as folded callouts with links back to the page). Notes stay in sync as you review.
- Write anything under `## My notes`; sync keeps it. Files HoverRead didn't create are never overwritten.
- **Build knowledge graph with Gemini** sends each lesson's title, summary and key terms (never the page text) and writes concept notes into `HoverRead/Concepts/`, linked to the lessons and to each other with `[[wiki links]]`, so Obsidian's graph view shows how your reading connects.

### Automation
Local API and `hoverread://` links for Shortcuts, Raycast and scripts. The API is off by default, listens on 127.0.0.1 only, needs a token, and refuses requests from web pages. Turn it on under menu → **Local API**, then *Copy token*.

```sh
curl -X POST http://127.0.0.1:47823/v1/speak -H "Authorization: Bearer <token>" -d '{"text":"Hello"}'
open "hoverread://lesson?url=https://example.com/post"
```

| Endpoint | |
|---|---|
| `GET /v1/status` | speaking, lesson and due counts |
| `POST /v1/speak` | `{"text": "..."}` reads it aloud |
| `POST /v1/stop` | stops speaking |
| `POST /v1/read-article` | reads the article in the front browser window, like ⌃⌥W |
| `GET /v1/lessons` | your lessons, with summaries and due dates |
| `POST /v1/lessons` | `{"url": "..."}` or `{"text": "...", "title": "..."}` makes a lesson |

Links: `hoverread://speak?text=…`, `stop`, `review`, `lesson?url=…`, `read-clipboard`.

### Planned
- Notes sidebar: a searchable brain-dump of passages you saved.
- Ask Gemini about a selection.
- A settings window and a model manager.

## Privacy
Speech, card picking, grading by default, scheduling and storage all stay on your Mac. Lessons live in `~/Library/Application Support/HoverRead/review/`. Only two things can reach the network. Smart skims use Gemini by default; everything else needs you to opt in:
- **Gemini** smart skim (the page text; Gemini is the default for skims, so switch to *On this Mac* under menu → Smart skim to keep pages local), card writing (the lesson's title and text), grading (the question, its key points and your answer) and the knowledge graph (titles, summaries and key terms).
- **Make a lesson from a link** loads the page you gave it.

## Requirements
- macOS 15+ on Apple silicon (tested on an M2 with 8 GB).
- Apple Intelligence cards: macOS 26+ with Apple Intelligence turned on.
- Gemini features: your own Google AI Studio key.

## Build and run
```sh
scripts/build-app.sh          # downloads + verifies the ptts runtime, builds and signs build/HoverRead.app
open build/HoverRead.app      # grant Accessibility when asked (or use clipboard mode)
swift run HoverReadChecks     # fixture checks: filter, tables, chunking, WAV, cards, FSRS, Obsidian, DOM, API, skim
```

Developer flags:
```sh
build/HoverRead.app/Contents/MacOS/HoverRead --self-test   # silent end-to-end speech check
.build/debug/HoverRead --render-review /tmp/review          # review screens as PNGs (cards from /tmp/review/page.txt)
.build/debug/HoverRead --review-gemini page.txt             # cards and a grade from Gemini
.build/debug/HoverRead --review-apple page.txt              # cards and a grade from Apple's on-device model
.build/debug/HoverRead --read-link <url> out.txt            # the article behind a link, as "Make a lesson from a link" sees it
.build/debug/HoverRead --obsidian-export <vault> [--graph]  # write lesson notes (and a Gemini concept graph) into a vault
.build/debug/HoverRead --export-audio in.txt out.m4a        # "Save as audio" from the command line
.build/debug/HoverRead --skip-test                          # muted check of section skipping and speed changes
.build/debug/HoverRead --skim page.txt [gemini|auto|apple|onDevice] [brief|standard|detailed]  # a smart skim of a page
.build/debug/HoverRead --render-transcript /tmp/shots       # the transcript mini player as PNGs
```

## Getting the TTS model
The model is gated and **not** included in this repo.

1. Accept the terms at https://huggingface.co/gradium/phonon-40m-multilingual
2. Sign in: `uvx --from huggingface_hub hf auth login`
3. Download into the git-ignored `models/` folder:
   ```sh
   uvx --from huggingface_hub hf download gradium/phonon-40m-multilingual \
     --local-dir models/phonon-40m-multilingual
   ```
4. Voices (Apache-2.0, 107 voices for en/fr/de/es/pt, ~26 MB): `scripts/fetch-voices.sh`
5. Quick test:
   ```sh
   uvx ptts --model ./models/phonon-40m-multilingual --lang en --quant q8 "Hello" -o hello.wav
   ```

## Gemini setup
HoverRead uses **Gemini 3.5 Flash Lite** with your own Google AI Studio key.

1. Create a key at https://aistudio.google.com/apikey
2. Store it in the Keychain under the name `GEMINI_API_KEY`:
   ```sh
   security add-generic-password -a "$USER" -s GEMINI_API_KEY -w   # prompts for the key, keeps it out of shell history
   ```
   Running from a terminal, `export GEMINI_API_KEY=...` also works.

The key is sent only in the `x-goog-api-key` header and never logged. Never commit your key; `.env` files are git-ignored.

## Icon
A highlighted line of text turning into a sound wave. Generated in code: `swift scripts/make-icon.swift Resources/AppIcon.icns docs/icon.png`. The menu bar uses a monochrome version (`MenuBarIcon.swift`).

## License
HoverRead's code is MIT licensed (see [LICENSE](LICENSE)).
The Phonon model weights are licensed **CC BY-NC 4.0** by Gradium (non-commercial use only) and are downloaded separately.
