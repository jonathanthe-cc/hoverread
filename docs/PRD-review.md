# HoverRead Review — Product Requirements Document

| | |
|---|---|
| Status | v0.1 built (2026-12-16), awaiting hands-on use |
| Parent | [PRD.md](../PRD.md), feature F8 |
| Platform | macOS 15+ on Apple silicon |

## 1. Summary

People read a lot and remember little, because the review step gets skipped. Review closes that loop inside HoverRead. Every page or concept you read becomes a **lesson** with a small deck of flashcards: **fill in the blank**, **multiple choice** and one **describe it in your own words**. The lesson comes back on a spaced schedule (1, 3, 7, 16, 35 and 90 days). When reviews are due, a rounded card slides in with a soft, two-note chime, and the review itself is a deck of rounded flashcards that turn over to show the answer.

## 2. Goals and non-goals

### Goals
1. Make reviewing **automatic**: no deck building. Listening to an article, or one click on a passage, is enough.
2. Test recall in three ways: recognition (multiple choice), cued recall (fill in the blank) and explanation (own words).
3. Remind at the right time, gently: a distinct, mellow sound, never a nag.
4. Keep the core private: cards can be made and checked entirely on the Mac. Gemini is opt-in.
5. Make it pleasant: the review should feel like turning over real cards.

### Non-goals (v1)
- Syncing lessons between devices, or sharing decks.
- Editing cards by hand, or importing Anki decks.
- Grading by an on-device language model. Own-words answers are checked by key-point overlap on the Mac, or by Gemini if you allow it.
- System notification banners. HoverRead shows its own reminder card (see R4.4).

## 3. Users and core scenarios

| # | Scenario | Expected result |
|---|---|---|
| S1 | Listen to more than half of an article (⌘A or ⌃⌥A, then Speak) | The page becomes a lesson. Reading it again later does not create a duplicate. |
| S2 | Highlight a passage and press the cards button in the bar | The bar says "Saved for review". It says "Already in reviews" for a repeat, and "Too short for cards" under 25 words. |
| S3 | Next day, at the Mac between 9:00 and 21:00 | A rounded card slides in at the top right ("2 lessons to review") with a soft chime. Review now opens the deck; Later offers 1 h, 3 h or tomorrow. |
| S4 | Review a lesson | About seven cards, in reading order: three blanks, three multiple choice, one own-words card. Each card turns over to show whether you were right, the answer, and the source sentence. |
| S5 | Own-words card | You type a few sentences and press ⌘↩. The back shows a verdict (Got it, Partly there, Worth another look), feedback, and the key points with the ones you covered ticked. You can correct the rating. |
| S6 | Finish a lesson | A score ring, "Next review in 3 days", and Next lesson or Done. |
| S7 | Choose Gemini | Unreviewed lessons get rewritten cards, and own-words answers are graded with written feedback. |

## 4. Functional requirements

### R1 Making lessons

| ID | Requirement |
|---|---|
| R1.1 | **Automatic:** an article or section read through HoverRead's article reader (label "Article …" or "Section …") becomes a lesson once you have listened to half of it, or to 90 s of it. The article must have at least 150 words. Menu: *Review settings → Make lessons from articles I listen to* (on by default). |
| R1.2 | **Manual:** the action bar's cards button (`rectangle.stack.badge.plus`) saves any selection of 25 words or more. |
| R1.3 | **One lesson per source.** The key is the page URL without its `#fragment`, plus the section if one was read, so each section of a page can be its own concept. Without a URL, the key is the app, the title and a hash of the text. |
| R1.4 | Reading a page again keeps its lesson and progress. If the text changed before the first review, the cards are remade. |
| R1.5 | Each lesson stores its title (page title cleaned of site suffixes: "Basic concepts of flexbox - CSS … \| MDN" becomes "Basic concepts of flexbox"), section, URL, app, the text it was made from (up to 60,000 characters), its cards, where the cards came from, its schedule and its review history. |

### R2 Cards

| ID | Requirement |
|---|---|
| R2.1 | Three kinds. **Fill in the blank:** a sentence with exactly one `____` and a 1–3 word answer. **Multiple choice:** 3–5 distinct options, exactly one right. **In your own words:** an open question with 2–5 key points and a model answer. |
| R2.2 | **On device (default):** `QuestionGenerator` finds key terms with Apple's NaturalLanguage tagger and patterns: code names (`flex-direction`), named things, numbers with units and years, and noun phrases that recur or appear in headings. It then greedily picks sentences that state something about a term no other card uses, at most two per section in the first pass so the deck covers the whole page. It skips code blocks, tables, questions, URLs and sentences that depend on the one before ("It …", "This …"). |
| R2.3 | On-device distractors are other key terms of the same kind from the same page, which makes them plausible. One-off noun phrases are excluded because they may be tagger misreads. Numbers get nearby values with the same unit ("40 ms" → 80 ms, 20 ms, 60 ms). |
| R2.4 | A definition sentence becomes a question: "Flexbox is a one-dimensional layout method …" → "Which of these is a one-dimensional layout method …?" Other sentences ask which option fills the blank. |
| R2.5 | **Gemini (opt-in):** `gemini-3.5-flash-lite`, `generateContent` with a JSON response schema. The prompt asks for cards about concepts, definitions, how and why; no trivia (authors, dates, navigation); self-contained wording; the page's language. Every card is validated (R2.1). If any kind is missing, the on-device cards stay. |
| R2.5a | **Apple Intelligence (opt-in, on device):** Apple's Foundation Models (macOS 26+, when Apple Intelligence is on) get the same brief as Gemini through a runtime-built generation schema, so the same strict parser checks the result. The page is cut to 6,500 characters to fit the ~4,000-token context. Measured on an M2 (8 GB): 6–7 cards in about 20 s. It sometimes marks a wrong option as correct, so it is offered as a choice, not the default. |
| R2.5b | **Quotes:** Gemini and Apple's model return, for each blank and multiple-choice card, the page sentence it comes from. A quote is kept only if it really is on the page (4+ words, normalized match); on-device cards always quote their source sentence. |
| R2.5c | **Summary:** each lesson gets two or three sentences on what the page says: from the AI writer when one is used, otherwise the page's most informative stand-alone sentences (`QuestionGenerator.digest`). Older lessons get one when loaded. |
| R2.6 | Cards are deterministic for the same text (seeded shuffle), so a lesson doesn't change between launches. |
| R2.7 | *Make new cards* (lesson context menu) regenerates them. |

### R3 Answer checking and scheduling

| ID | Requirement |
|---|---|
| R3.1 | Blanks are lenient. Case, accents, punctuation and a leading "the/a/an" are ignored; plurals match; one typo is allowed from 5 letters and two from 9. Numbers must be exact. Gemini's alternative answers are accepted too. |
| R3.2 | Own words, on device: each key point counts as covered when the answer shares ≥ 34% of its content words (5-letter stems, common words ignored), and half-covered from 15%. The back says the check is rough and shows the model points. |
| R3.3 | Own words with Gemini: only the question, key points, model answer and your answer are sent, **not the page**. It returns a 0–1 score, one or two sentences of feedback, and the missed points. If the call fails, the on-device check is used. |
| R3.4 | You can override the own-words rating (Missed / Partly / Got it). That rating becomes the card's score. |
| R3.5 | The lesson score is the mean of its card scores, turned into an FSRS grade: below 50% *again*, below 80% *hard*, below 95% *good* (on a first review, also above), else *easy*. **FSRS-5** with its default weights keeps a memory *stability* (days until recall falls to 90%) and a *difficulty* (1–10) per lesson; the next review is due when predicted recall reaches 90%, capped at 365 days. First good review → 3 days; five good reviews in a row → over a month. A forgotten lesson loses most of its stability and comes back within 2 days (a relearning step). Practising early on the same day only nudges stability (at most ×1.5). Lessons saved with the old fixed steps still load and switch over at their next review. The tile shows five strength segments: remembered for 3, 7, 21, 45 and 90+ days. |
| R3.6 | A new lesson is first due one day after it is made: sleep first, then recall. You can practise any lesson early by tapping it, which counts as a review. |

### R4 Reminders and sound

| ID | Requirement |
|---|---|
| R4.1 | Checked every minute. A reminder shows only when: lessons are due, reminders are on, it is between 9:00 and 21:00, HoverRead isn't speaking, the review window is closed, the last reminder was at least 3 hours ago (or the snooze has passed), and there was keyboard or mouse input in the last 2 minutes, so a reminder never waits on an empty desk. |
| R4.2 | **The chime** is HoverRead's own, synthesized in code (`Chime`), so it can't be confused with a system sound. Two notes rising a fourth (G4 → C5) in a felt-mallet marimba timbre: 12 ms rounded attack (no click), a quickly fading woody 4th partial, a slightly detuned twin for warmth, a small room reflection, a peak of 0.32, and a 0.3 s fade. About 1.9 s long. It is played with `AVAudioPlayer` from memory. |
| R4.3 | The reminder card is a rounded (22 pt) material card at the top right with a fanned deck icon, "N lessons to review", the first title "and N more", **Review now** and **Later** (in an hour, in 3 hours, tomorrow at 9:00). It slides in, never takes focus, and hides itself after 30 s. |
| R4.4 | It is a custom panel rather than a `UNUserNotification`, because system notifications need a signed, notarized bundle to be reliable, can't play a sound synthesized at runtime, and can't hold this layout. Revisit at M6 Release. |
| R4.5 | Menu: *Review settings → Remind me when reviews are due*, *Play the reminder sound*, *Show the reminder now*. |

### R5 Review window

| ID | Requirement |
|---|---|
| R5.1 | Menu bar → **Review lessons… (N due)** opens a 640 × 720 window with a transparent title bar over a soft violet/teal backdrop. |
| R5.2 | **Home:** title and due count; a Gemini choice card until you choose (R6.1); a gradient **"N lessons are ready"** card (↩ starts it) or **All caught up** with the next date; a two-column grid of rounded lesson tiles showing a due chip, title, site or app, card count and six progress segments, one per interval. Tile context menu: Review now, Open page, Make new cards, Delete lesson. |
| R5.3 | **Session:** the cards of the due lessons are mixed (`ReviewQueue`), up to three lessons at a time: never two in a row from the same lesson while another in the group has cards left, kinds varied where there's a choice, and each lesson's own-words card last. A lesson is scored and scheduled when its last card is answered, so leaving early keeps the lessons already finished. The header shows "Card 5 of 14 · 2 lessons" and the card's page, unless the page's name contains the answer; then it appears once the card is turned. A progress bar with one segment per card, coloured by result (a plain bar above 60 cards); the current card in front of the rest of the deck. Cards are white rounded rectangles (28 pt continuous corners, soft shadow) with a kind chip in each kind's colour: indigo for blanks, teal for multiple choice, orange for own words. Text is set in a serif face for a paper feel. |
| R5.4 | **Blank:** the blank is a tinted pill that fills in as you type. Return checks; an empty Return shows the answer. **Multiple choice:** lettered rows; keys 1–4 or a click; right and wrong are marked in place for 0.7 s before the card turns over. **Own words:** a text area with ⌘↩. |
| R5.5 | Cards **turn over** with a 3D flip (spring animation; the front shows until 90°). The back shows the result badge, the answer, what you said, and the source sentence with the answer highlighted. Next with ↩, Esc to leave. |
| R5.6 | **Summary:** once, at the end of the session: an animated score ring, "9 of 14 right", a line that fits the score, and each lesson's score and next review, weakest first. |
| R5.7 | Light and dark mode. Every action works from the keyboard. |
| R5.8 | Tiles show the lesson's summary (three lines), except while the lesson is due: reading it first would spoil the review. The back of a blank or multiple-choice card has **Open the page at this sentence**: a text fragment link (`#:~:text=start,end`, the first and last four words for long sentences) that Safari and Chromium browsers scroll to and highlight. |
| R5.9 | **Do you remember?** Up to three sentences on Home with the key term blanked; click to see it. They come from passages you saved by hand (up to 420 characters; the first sentence holding a key term) and the sentences behind the cards, one per lesson first, each sentence once, up to 260 characters. Lessons that are due are left out, so their answers aren't shown just before the review. The order is seeded by the date: stable all day, different tomorrow. Once revealed, each links back to its place on the page. Nothing here is scored. |

### R6 Gemini and privacy

| ID | Requirement |
|---|---|
| R6.1 | The default writer is **ask**: cards are picked from the page on device, and Home shows "Sharper questions with an AI?" with **Use Gemini** (the page text is sent to Google), **Apple Intelligence** (stays on this Mac; shown only when available) or **Keep as is**. Nothing is sent before you choose Gemini. The choice can be changed under *Review settings → Cards written by*. |
| R6.2 | Card writing sends the lesson's title and text (first 24,000 characters). Grading sends only what R3.3 lists. Both use the key from `GEMINI_API_KEY` or the Keychain, sent only in the `x-goog-api-key` header and never logged (parent PRD F6.1). |
| R6.3 | Busy responses (429, 503) are retried after 2 s and then 6 s; other failures leave the on-device cards and show a short note on Home. |
| R6.4 | Lessons are stored only in `~/Library/Application Support/HoverRead/review/lessons.json` (ISO dates, atomic writes). Delete a lesson from its tile. |

### R7 Lessons from links

| ID | Requirement |
|---|---|
| R7.1 | Menu → **Make a lesson from a link…** (prefilled from the clipboard when it holds a URL), `POST /v1/lessons {"url"}`, or `hoverread://lesson?url=`. |
| R7.2 | The page loads in a hidden `WKWebView` with a non-persistent data store (no cookies, logins or history), waits 1.5 s after load for script-rendered articles, and runs `DOMTree.script`, which turns the DOM into the same role tree Safari's Accessibility API gives (landmarks, headings, lists, tables, inline elements). `ArticleExtractor` then keeps the article exactly as ⌃⌥W would. Pages behind a login give only what a signed-out visitor sees. |

### R8 Obsidian and the knowledge graph

| ID | Requirement |
|---|---|
| R8.1 | Menu → **Obsidian → Sync lessons to an Obsidian vault…** picks the vault. Notes go to `HoverRead/` (one per lesson) and `HoverRead/Concepts/`. Sync runs 2 s after lessons change, and on demand. |
| R8.2 | A lesson note has YAML front matter (`hoverread: managed`, title, source, app, created, next_review, reviews, last_score, remembered_days, tags), a summary callout, the source link, concept links, key points, and each card as a folded `> [!question]-` callout with its answer and an *in context* link. |
| R8.3 | Everything from `## My notes` down is carried over on every sync. A file without `hoverread: managed` in its front matter is never overwritten. |
| R8.4 | **Build knowledge graph with Gemini** sends each lesson's title, summary and key terms (never the page text) plus the existing concept names, and gets back concepts with a one-line description, the lessons they appear in and typed links to other concepts ("contrasts with", "part of"). The answer is checked: duplicate names merged, unknown lessons and dangling or self links dropped, empty concepts removed. It is stored in `review/graph.json`; concept notes list the lessons and related concepts as `[[wiki links]]`, and lesson notes link their concepts, so Obsidian's graph view shows the web. |

## 5. Non-functional requirements

| Area | Target |
|---|---|
| Speed | On-device cards for a 3,000-word article in under 1 s, off the main thread when automatic. Gemini cards in about 2–5 s, in the background; the lesson is usable with on-device cards meanwhile. |
| Privacy | No network unless Gemini is chosen. No analytics. Lesson text stays on the Mac. |
| Quietness | At most one reminder every 3 hours; never during speech, at night, or when you're away. |
| Testability | Generator, answer checking, schedule, Gemini parsing and the chime are pure code in `HoverReadCore`, covered by `swift run HoverReadChecks`. Screens render offscreen with `HoverRead --render-review <dir>`. |

## 6. Architecture

```
HoverReadCore/Review/
  ReviewModels.swift      Lesson, ReviewQuestion, ReviewSchedule, Stable (seeded hash/shuffle)
  QuestionGenerator.swift on-device cards (NaturalLanguage + patterns)
  AnswerCheck.swift       lenient blanks, key-point coverage
  GeminiReview.swift      request bodies with JSON schema, strict parsing, grading
  Chime.swift             the reminder sound, WAV encoding
HoverRead/Review/
  ReviewCenter.swift      lessons store, capture, card writing, grading, schedule, reminder checks
  GeminiClient.swift      key lookup (env → Keychain), generateContent, retries
  ReviewToast.swift       reminder card panel, chime player
  ReviewWindow.swift      home, deck, cards, flip, summary, offscreen snapshots
```

Data flow: action bar (Speak or the cards button) → `ReviewCenter.add` → `QuestionGenerator` (and Gemini if chosen) → `lessons.json` → minute timer → `ReviewToast` + `Chime` → review window → `AnswerCheck` or Gemini grade → `ReviewSchedule.record`.

## 7. Milestones

| Milestone | Scope | Status |
|---|---|---|
| R-M1 Core | Models, on-device generator, answer checks, schedule, chime, Gemini parsing; fixture checks | Done |
| R-M2 App | Capture from the bar and from listening, store, reminders, review window, menu | Done; needs hands-on use |
| R-M3 Tuning | Generator quality on 20 real pages (docs, blogs, Wikipedia); reminder timing from real use | Next |
| R-M4 Notes link | Saved notes (parent M4) can become lessons; a lesson links back to its notes | After parent M4 |
| R-M5 Polish | Settings pane (hours, gap, sound volume), "review all early", streaks, export to Markdown/Anki | Later |

## 8. Success metrics (local, never uploaded)
- Due lessons reviewed within 24 h of their reminder: ≥ 70%.
- Share of on-device cards a reviewer would keep (judged in R-M3): ≥ 80%.
- Reminders dismissed with no review: ≤ 30%; if higher, lengthen the gap.

## 9. Risks

| Risk | Mitigation |
|---|---|
| On-device cards are sometimes awkward (the tagger misreads verbs as nouns; generic terms) | Phrase splitting at plural-looking words, one-off phrase filter, a generic-word penalty, Gemini opt-in, Make new cards; tune in R-M3 |
| Auto-capture makes too many lessons | Only articles, only after half or 90 s of listening, at least 150 words, one per URL+section; toggle in the menu |
| Reminders feel naggy | 3 h gap, daytime only, only when you're active, Later options, toggle |
| The Keychain asks "allow HoverRead?" the first time Gemini is used, and again after an ad hoc re-sign | Sign with a stable identity (build script); env var for development |
| Page text sent to Google | Explicit opt-in card that says so; grading never sends the page |

## 10. Open questions
1. Should practising a lesson early move its schedule? (v1: yes, it counts as a review.)
2. Should the first review be the same evening instead of the next day for very short passages?
3. Should a lesson merge the sections of one page into a single concept map later?
