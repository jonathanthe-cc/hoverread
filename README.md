<img src="docs/icon.png" width="128" alt="HoverRead icon: a highlighted line of text turning into a sound wave">

# HoverRead

A local-first macOS menu bar app that reads text aloud from any app, and turns what you read into flashcards you actually review.

Highlight text anywhere (or rest the pointer on a highlight) and a small bar offers **Speak**. Speech is synthesized on your Mac with [Phonon 40m multilingual](https://huggingface.co/gradium/phonon-40m-multilingual). Articles you listen to become review lessons, scheduled with FSRS, that can be mirrored into Obsidian.

> Status: v0.3. Reading, notes, Ask Gemini, review, Obsidian sync, audio export and the local API work.

## Keys

| Key | What it does |
|---|---|
| Highlight, or hover a highlight | Shows the bar: Speak, voice ‹ › switcher, save for review, preview of what will be spoken |
| **⌥⌘R** | Read the selection now (falls back to ⌘C for apps like Zed). Without the Accessibility permission: read the clipboard |
| **⌃⌥A** | Read the page under the pointer in a PDF, or the section under the pointer on a web page |
| **⌃⌥C** | Read the PDF chapter (or section) under the pointer, with the book's contents beside the transcript |
| **⌃⌥W** | Read the whole article of the front web page, without menus, sidebars, ads, comments or page extras, and without selecting anything |
| **⌃⌥S** | Smart skim of the front page: a model picks the passages worth reading, marks them on the page and reads just those |
| **⌃⌥[** / **⌃⌥]** | While listening: previous / next section |
| **Esc** | Stop speaking, cancel a skim, clear skim highlights |

⌘A still works too, but the browser then highlights the whole page.

Every key, menu command, link and API endpoint on two pages: [docs/cheatsheet.pdf](docs/cheatsheet.pdf) (source: `docs/cheatsheet.html`).

## Features

### Reading
- **Selection detection** in any app through the macOS Accessibility API. Without the permission HoverRead runs in **clipboard mode**: copy text, then press ⌥⌘R (or menu → Read clipboard).
- **On-device speech** in English, French, German, Spanish and Portuguese, with 107 voices, three deliveries (Steady, Natural, Expressive) and four speeds. Falls back to the system voice if the model is missing.
- **Article reading** on web pages: the page's accessibility tree (landmarks, headings, DOM classes) keeps the article and skips navigation, sidebars, ads, comments, related posts and cookie banners. The bar says what was skipped.
- **Structure-aware reading:** headings, paragraphs and lists get their own pauses; tables are announced with their columns and each row is read against its headers ("Ana: Age 31, City Lisbon"). Glued words, citation marks and ALL-CAPS lines are repaired. Code blocks, formulas (LaTeX `$$…$$`, maths lines from PDFs, MathML/KaTeX/MathJax on web pages) and Chinese, Japanese or Korean text are skipped with a short note ("Formula skipped.", "Japanese text skipped."), once per run; a formula inside a sentence is said as "formula", and a few CJK characters inside a Latin sentence are left out. Formulas are only skipped by the voice: notes keep them as Markdown LaTeX (`$…$` in a sentence, `$$ … $$` on their own lines), so they render in Obsidian, Typora or GitHub. Web maths is turned into LaTeX (Wikipedia's TeX, or built from MathML fractions, roots and scripts), and maths lines from PDFs are converted (x² + ∑ᵢ αᵢ → `x^{2} + \sum_{i} \alpha_{i}`). Smart filter: table pipes, markup and symbols are not read. Menu → **Tables**, **Pauses** and **Speech filter** to adjust.
- **Reading marker:** a highlighter follows the sentence being read in the app or web page it came from (scrolling web pages along), and the bar shows the sentence with the current word marked. It shows only on that page: switch to another app, window or browser tab and it hides; come back and it returns.
- **Transcript mini player:** a floating window, top-right until you move it, shows the text being read in large type, following along sentence by sentence (read text fades, the current word is marked). It stays put while you switch tabs or apps, so you don't lose your place. Click a paragraph to read from there; A−/A+ for size; buttons to save for review or copy as Markdown. Menu → *Show transcript in a mini player* turns it off.
- **PDF chapters (⌃⌥C):** a PDF with bookmarks is read one chapter at a time, not just page by page or all at once. A book with *Part I, Part II* at the top is read by the chapters inside the parts, and a paper by its sections. Without bookmarks, HoverRead looks for "Chapter 3" or "Part II" headings at the top of pages. The chapter is read with its title and section titles as headings, without running heads ("CHAPTER 3. THE TITLE 45", "Taxation continued") or page numbers. The mini player gets a **contents sidebar**: every chapter, with the sections of the one being read under it. Click a section to carry on from there, or a chapter to read it. When a chapter ends, *Next chapter* reads the next one. ⌃⌥A pages show the contents too. The sidebar button in the mini player's header hides it. Works in Preview and other apps that report the PDF's file to accessibility. Where the app doesn't report it (some browser PDF viewers), ⌃⌥C reads the page instead.
- **Smart skim (⌃⌥S, or ✦ on the bar for long selections):** the page is split into numbered blocks and a model picks the ones worth reading for a quick summary, answering with block numbers so every passage is the page's own words. The passages are marked in green on the page, read aloud, shown in the mini player with a one-line summary, and can be saved as a lesson or copied as a Markdown note. Picked by **Gemini** by default (the page text is sent to Google; needs your key). Without a key, or if Gemini fails, **Apple Intelligence** on your Mac picks instead, else HoverRead's own picker (no model). For skims that never leave your Mac, choose *On this Mac* or *Apple Intelligence*. Menu → *Smart skim* for the model, the length (a tenth, a fifth or a third of the page) and whether to read aloud.
- **Automatic skim of blog posts:** menu → *Smart skim → Skim blog posts automatically*. When a page in your browser has settled and looks like a blog post or essay (its address, length and how much of it is prose), HoverRead skims it without a key press and marks the passages worth reading in green, with a one-line summary in the bar. It isn't read aloud; press Speak for that. Each page is skimmed once, nothing starts while you're listening, and search, mail, social, shopping, docs, home and listing pages are never skimmed. After an automatic skim, the menu offers *Don't auto-skim <site>*. At most 10 automatic skims a day use Gemini, so Ask Gemini and Practice keep their share of the free tier; after that they're picked on your Mac. Off by default, because it sends pages to Google without you asking each time.
- **While listening:** previous/next section and slower/faster buttons in the bar. A speed change carries on from where you are.
- **Save as audio:** menu → *Save last reading as audio…* writes an .m4a with your voice and pauses, about 10× faster than real time on an M2.

### Notes
- **Add to Note** (the note button on the bar, or menu → *Add last selection to Notes*) saves the passage with its app, window title, page address (when the browser shares it) and time. Saving the same passage again keeps the one you have.
- Menu → **Open Notes…**: a sidebar of everything you saved, pinned notes first, grouped **by day** or **by source**. Full-text search (SQLite FTS5) covers the passage, its source, tags and Gemini answers; prefixes match ("flex" finds "flexbox") and accents are ignored.
- Edit the text, add tags, pin, **Speak** a note, **Ask Gemini** about it, delete (⌘Z or the Undo bar brings it back).
- **Export** one note, the selected ones or all of them to a Markdown file, or copy them as Markdown (passage quoted, link, tags, then each question and answer).
- **Dock to screen edge** turns the window into a narrow panel on the right of the screen that floats over what you read.
- Stored in `~/Library/Application Support/HoverRead/notes.sqlite`. No sync.

### Ask Gemini
- The speech-bubble button on the bar (or menu → *Ask Gemini about last selection…*) opens a floating panel with the passage attached. It takes your typing without pulling the app you read in to the back.
- Quick prompts **Explain**, **Summarize**, **Translate** (into your Mac's language) and **Define**, or type your own question. Ask follow-ups: the conversation is kept.
- The answer streams in (first words in about a second with Gemini 3.5 Flash Lite). **Copy**, **Speak** or **Save to Notes**; asked from a note, answers are added to that note.
- Gemini gets the passage as selected, not smart-filtered, because it understands tables and Markdown.
- The first time, the panel says the passage will be sent to Google and asks to continue. Without a key, it asks for one and stores it in the Keychain. Menu → *Ask Gemini settings* to replace or remove the key, or change the model ID.

### Review
- Every article you listen to (half of it, or 90 seconds), or passage you save with the cards button, becomes a **lesson**: fill-in-the-blank cards, multiple choice, one "in your own words" card, and a short summary.
- **FSRS scheduling** (the model Anki uses): lessons you remember well spread out to weeks and months; ones you forget come back within two days. A small reminder card and a soft two-note chime say when some are due (daytime only, and only while you're at the Mac).
- **Who writes the cards:** by default, HoverRead picks them from the page's own sentences on your Mac. You can opt in to **Gemini** (best cards; the page text is sent to Google) or **Apple Intelligence** (on device, macOS 26+, slower and sometimes wrong). The same model grades your own-words answers.
- Each card **links back to its sentence** on the page (`#:~:text=` links highlight it in Safari and Chromium browsers).
- **Mixed sessions:** cards from different lessons are shuffled together, so you also have to work out what each one is about. Each lesson is scored as soon as its last card is answered. A lesson that's due hides its summary until you've reviewed it.
- **Do you remember?** Home shows a few sentences from what you read, different each day, with a key word missing. Think of it, then click to check.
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
| `POST /v1/practice` | `{"text": "...", "title": "...", "url": "..."}` makes a practice exercise in the background |

Links: `hoverread://speak?text=…`, `stop`, `review`, `lesson?url=…`, `read-clipboard`, `notes`.

### Planned
- A settings window and a model manager.

## Privacy
Speech, card picking, grading by default, scheduling and storage all stay on your Mac. Lessons live in `~/Library/Application Support/HoverRead/review/`, notes in `notes.sqlite` next to it. Only two things can reach the network. Smart skims use Gemini by default; everything else needs you to opt in:
- **Gemini** Ask Gemini (the passage and your questions, after a one-time notice), smart skim (the page text, also for automatic skims of blog posts once you turn them on; Gemini is the default for skims, so switch to *On this Mac* under menu → Smart skim to keep pages local), card writing (the lesson's title and text), grading (the question, its key points and your answer) and the knowledge graph (titles, summaries and key terms).
- **Make a lesson from a link** loads the page you gave it.

## Requirements
- macOS 15+ on Apple silicon (tested on an M2 with 8 GB).
- Apple Intelligence cards: macOS 26+ with Apple Intelligence turned on.
- Gemini features: your own Google AI Studio key.

## Build and run
```sh
scripts/build-app.sh          # downloads + verifies the ptts runtime, builds and signs build/HoverRead.app
open build/HoverRead.app      # grant Accessibility when asked (or use clipboard mode)
swift run HoverReadChecks     # fixture checks: filter, tables, chunking, WAV, cards, FSRS, Obsidian, DOM, API, skim, notes, Ask Gemini
```

Developer flags:
```sh
build/HoverRead.app/Contents/MacOS/HoverRead --self-test   # silent end-to-end speech check
.build/debug/HoverRead --render-review /tmp/review          # review screens as PNGs (cards from /tmp/review/page.txt)
.build/debug/HoverRead --render-notes /tmp/notes           # notes window and Ask Gemini panel as PNGs (sample notes)
.build/debug/HoverRead --ask-gemini passage.txt "question"  # stream an Ask Gemini answer to the terminal
.build/debug/HoverRead --review-gemini page.txt             # cards and a grade from Gemini
.build/debug/HoverRead --review-apple page.txt              # cards and a grade from Apple's on-device model
.build/debug/HoverRead --read-link <url> out.txt            # the article behind a link, as "Make a lesson from a link" sees it
.build/debug/HoverRead --obsidian-export <vault> [--graph]  # write lesson notes (and a Gemini concept graph) into a vault
.build/debug/HoverRead --export-audio in.txt out.m4a        # "Save as audio" from the command line
.build/debug/HoverRead --skip-test                          # muted check of section skipping and speed changes
.build/debug/HoverRead --skim page.txt [gemini|auto|apple|onDevice] [brief|standard|detailed]  # a smart skim of a page
.build/debug/HoverRead --blog-check <url>...                 # would an automatic skim start on these pages, and why
.build/debug/HoverRead --chapters book.pdf [n]                # the chapters ⌃⌥C reads, or chapter n's text
.build/debug/HoverRead --render-transcript /tmp/shots [book.pdf n]  # the transcript mini player as PNGs (with a PDF: chapter n and its contents)
```

### Practice (in progress)

Select a passage about Python or Go and press **</>** in the action bar. HoverRead asks Gemini for an exercise in the background (about 2 minutes), runs it in a sandbox to check it works, and shows a card when it's ready. In the Practice window (menu: **Practice…**) you write the answer from memory, say how sure you are, run the tests on your Mac, and explain why it works. Hints open after your first try. An optional **Teacher** column explains ideas without giving answers or hints. Exercises come back the next day and later, as new problems with new data, then as find-the-bug, what-does-it-return and harder versions as you improve. **Start a session** mixes what's due into 10, 20 or 30 minutes, and ends with three short questions about how it went (they stay on your Mac). After a failed run, **Explain my mistake** gives a nudge, never the fix.

What Practice sends to Google: the passage, your explanations (for grading), your questions to the teacher with the exercise's task, and your code with its failing tests when you press Explain my mistake. Otherwise your code stays on the Mac, and so do your confidence, scores and reflections. Go exercises need the official Go toolchain; Python ones install a private Python with numpy and pandas on first use (about 200 MB, needs `uv`).

Developer commands:

```sh
.build/debug/HoverRead --practice-setup                     # a private Python with numpy and pandas (about 200 MB, needs uv)
.build/debug/HoverRead --practice passage.txt [python|go]   # one exercise from a passage, checked by running it offline in a sandbox
.build/debug/HoverRead --practice-set passages.json out/    # a whole set; run again to fill in what failed (see Tools/PracticeSet)
.build/debug/HoverRead --practice-demo out/go-maps.json --auto shots/   # walks one exercise through the window, with pictures
```

The code editor is CodeMirror 6, bundled in `Resources/editor`. To rebuild it: `cd Tools/editor && npm install && npm run build`.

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
2. Paste it when Ask Gemini asks for it (or menu → *Ask Gemini settings → API key…*), or store it in the Keychain under the name `GEMINI_API_KEY` yourself:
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
