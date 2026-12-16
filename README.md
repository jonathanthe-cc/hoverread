<img src="docs/icon.png" width="128" alt="HoverRead icon: a highlighted line of text turning into a sound wave">

# HoverRead

A local-first macOS menu bar app: highlight text anywhere, hover over it, and **speak it**, **save it to notes**, or **ask Gemini** about it.

> Status: v0.1 in progress. Highlight detection, action bar and on-device speech work; notes and Gemini are next. See [PRD.md](PRD.md).

## Build and run
```sh
scripts/build-app.sh          # downloads + verifies the ptts runtime, builds and signs build/HoverRead.app
open build/HoverRead.app      # grant Accessibility when asked
swift run HoverReadChecks     # filter / table / chunking / WAV / review-card checks
build/HoverRead.app/Contents/MacOS/HoverRead --self-test   # silent end-to-end speech check
.build/debug/HoverRead --render-review /tmp/review          # review screens as PNGs (cards from /tmp/review/page.txt)
```
Highlight text anywhere, or rest the pointer on a highlight, and a small bar offers **Speak**. **⌥⌘R** reads the selection on demand (falls back to ⌘C for apps like Zed). **⌃⌥A** takes just the page under the pointer in a PDF, or on a web page the section under the pointer. **⌃⌥W** reads the whole article of the front web page, without menus, sidebars, ads, comments or page extras like data previews, and without selecting anything. (⌘A still works too, but the browser highlights the whole page.) **Esc** stops speech.

## Features (planned)
- Detects highlighted text under the pointer in any app (macOS Accessibility).
- Text-to-speech with [Phonon 40m multilingual](https://huggingface.co/gradium/phonon-40m-multilingual), fully on device (en, fr, de, es, pt).
- Smart filter: skips table pipes, markup and symbols; reads only words and numbers.
- Article reading on web pages: uses the page's accessibility tree (landmarks, headings, DOM classes) to keep the article and skip navigation, sidebars, ads, comments, related posts and cookie banners. The bar says what was skipped.
- Reading marker: a highlighter follows the sentence being read in the app or web page it came from (scrolling web pages along), and the bar shows the sentence with the current word marked.
- Structure-aware reading: headings, paragraphs and lists get their own pauses; tables are announced with their columns and each row is read against its headers ("Ana: Age 31, City Lisbon"). Glued words, citation marks and ALL-CAPS lines are repaired, and code blocks are skipped. Menu bar → **Tables** and **Pauses** to adjust.
- Review: every article you listen to (or passage you save with the cards button) becomes a lesson of flashcards: fill in the blank, multiple choice and one "in your own words". Lessons come back after 1, 3, 7, 16, 35 and 90 days, announced by a small reminder card and a soft two-note chime. Cards are made on the Mac; Gemini can write and grade them if you opt in. See [docs/PRD-review.md](docs/PRD-review.md).
- Notes sidebar: a searchable brain-dump of passages you saved.
- Ask Gemini: the only network feature, using your own API key stored in the Keychain.

## Requirements
- macOS 15+ on Apple silicon (tested on M2, 8 GB).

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
Ask Gemini uses **Gemini 3.5 Flash Lite** with your own Google AI Studio key.

1. Create a key at https://aistudio.google.com/apikey
2. Either paste it in HoverRead's Settings (stored in the Keychain), or, for development, store it in the Keychain yourself:
   ```sh
   security add-generic-password -a "$USER" -s GEMINI_API_KEY -w   # prompts for the key, keeps it out of shell history
   ```
   Running from a terminal, `export GEMINI_API_KEY=...` also works.

Never commit your key. `.env` files are git-ignored.

## Icon
A highlighted line of text turning into a sound wave. Generated in code: `swift scripts/make-icon.swift Resources/AppIcon.icns docs/icon.png`. The menu bar uses a monochrome version (`MenuBarIcon.swift`).

## License
HoverRead's code is MIT licensed (see [LICENSE](LICENSE)).
The Phonon model weights are licensed **CC BY-NC 4.0** by Gradium (non-commercial use only) and are downloaded separately.
