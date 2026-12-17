# HoverRead 1.0 Developer Learning — Product Requirements Document

| | |
|---|---|
| Status | Draft v0.3 (2026-12-17), not built. v0.3: Go needs the official toolchain, TypeScript type errors block running, one global default language. v0.2: swappable model provider (Gemini first), pluggable language runners (TypeScript first, then Go; Python and SQL later), Practice as its own session next to Review, mixed-topic tuning set. |
| Parent | [PRD.md](../PRD.md); builds on [PRD-review.md](PRD-review.md). Replaces [PRD-listen.md](PRD-listen.md) as the next track (that one is shelved). |
| Platform | macOS 15+ on Apple silicon |

## 1. Summary

HoverRead turns what a developer reads into evidence that they can **use** it. Highlight a paragraph about `groupby()` anywhere on screen and choose **Practice**: HoverRead writes a small coding challenge from it ("Aggregate sales by region"), runs your code against tests on the Mac, and later brings the concept back as a different exercise: complete a missing line, fix a bug, predict an output, write it from scratch, explain it, solve a harder variant.

Each activity collects a different kind of evidence, and the skill view shows which you have for each concept:

| Activity | Evidence collected |
|---|---|
| Reading | Exposure to a concept |
| Flashcards | Recall |
| Teach-back | Conceptual understanding |
| Code completion | Implementation |
| Debugging | Diagnostic reasoning |
| Code tracing | Execution understanding |
| Coding problems | Problem solving |
| Interview simulation | Communication and technical readiness |

## 2. Critique of the plan, and what changes because of it

The direction is right: "turn anything into a coding challenge" is HoverRead's most distinctive possible feature, and it makes global selection much more valuable. Six adjustments make it buildable and trustworthy:

1. **One verified challenge, many exercises.** Generating five exercises independently with an LLM gives five chances to be wrong (a test that fails on the correct answer, a "bug" that isn't one, a tracing answer the model guessed). Instead the model writes **one challenge spec**: setup data, a reference solution, tests, the lines worth blanking and a few candidate bugs. HoverRead **runs** the reference against the tests before showing anything, and discards specs that fail. Every other exercise is **derived** from that verified spec and checked by running it: completion = blank the marked lines of the reference; debugging = a candidate bug that the tests really catch; tracing = run the reference and ask for its real output; harder variant = a second spec built on the first. Only teach-back and interview questions are graded by a model. This is the core design decision (R2). Because the derivation is verified by execution rather than by parsing, it works the same in every language.
2. **Code execution decides the architecture, so it is pluggable per language.** Generated code is untrusted and must run offline, fast and without setup. Each language is a **runner** behind one interface (R3). **TypeScript first**: JavaScriptCore is built into macOS, so it runs in-process with a bundled TypeScript compiler, no download, no toolchain, and type errors become useful feedback. **Go second**: the local `go` toolchain when installed, run under `sandbox-exec` (this Mac has none yet; HoverRead offers the install). **SQL after**, on the SQLite that ships with macOS. **Python** (Pyodide in a web view, for pandas-style docs) is a later runner, not the foundation. The exercise language follows the passage: TypeScript docs give TypeScript exercises; a language-neutral passage (an algorithm, a concept) uses your preferred language.
3. **Don't treat the five MVP blocks as one release.** Ship the challenge loop end to end for **TypeScript first** (generate → solve → run → hints → review), then add the derived exercise kinds, then skill tracking, then Go and SQL, then interviews. Interview simulation is the biggest and least verifiable; it comes last and stays basic.
4. **"Practice" and "Generate coding challenge" are the same button.** The bar gets **Practice**, which starts at the right rung of the ladder for that concept (a first meeting starts with completion; a mastered concept gets a harder problem). Concepts are saved by any Practice, so "Save concept" can be the existing cards button. **Practice is its own session, next to Review**: Review stays the quick card session; Practice is the longer coding session with its own window, menu item and due count. Both share the same concepts and evidence.
5. **The unit changes from "lesson" to "concept".** Skill tracking needs a stable identity ("TypeScript · Array.reduce"), not a page. Lessons stay as sources; concepts link to them, and the knowledge graph already names concepts. Each concept keeps evidence per activity, and FSRS schedules each **(concept, activity)** pair, so recall can be strong while implementation is weak.
6. **Diagrams belong in Explain and teach-back**, where they help most: Explain answers with text plus a Mermaid diagram when the concept is a process, flow or structure; teach-back can ask you to order or label one. (From the earlier discussion; not in the MVP list, so it is scoped small here.)

Two consequences to accept up front:
- **A strong model is required** for challenge generation; Apple's on-device model is not reliable at writing code with tests. **Gemini only for now**, but every model call goes through one provider interface (R8), so another provider is one adapter plus its API key. Without a key, Practice offers flashcards and teach-back only.
- **Verbal answers in interviews need speech input.** That brings back speech recognition, but in a much smaller form than Listen Along: push-to-talk on your own microphone, short answers, Apple's on-device recognizer or Parakeet. Deferred to M5.

## 3. Goals and non-goals

### Goals
1. From any selection, a runnable, verified coding exercise in under 15 s.
2. Grade code objectively (tests), and explanations with a rubric.
3. Bring concepts back as different activities over time, so you build every kind of evidence, not just recall.
4. Show, per concept, what you can actually do, and recommend the next exercise.
5. Keep the reading features as they are.

### Non-goals (v1)
- Languages beyond TypeScript/JavaScript, Go, SQL and (later) Python. Rust, Java and others only if the runner interface proves cheap to extend.
- Model providers other than Gemini in v1 (the interface exists; only the Gemini adapter ships).
- Installing arbitrary packages, network access from exercises, multi-file projects.
- Competitive-programming style judges, leaderboards, sharing.
- An IDE. The editor is for 5–40 line answers.

## 4. Scenarios

| # | Scenario | Expected result |
|---|---|---|
| P1 | Highlight a paragraph on `Array.prototype.reduce` in MDN (or `groupBy`, `Map`, generics); Practice | Within ~10 s a Practice window: "Total sales by region", sample data, a typed starter function, 3 visible tests and hidden ones. |
| P1b | Highlight a paragraph on Go's `sync.WaitGroup` (once Go is set up), or on SQL window functions (once SQL ships) | The same loop in that language: Go runs against `go test`-style checks; SQL runs a query against a seeded SQLite database and compares the result table. |
| P2 | Write the answer, ⌘↩ | Runs in about a second (first run of a session: a few seconds to load). Each test shows pass/fail, expected vs actual; stdout and the error with its line. |
| P3 | Stuck: Hint | Three graded hints (what to use → how to call it → nearly the line); each used hint lowers the score. "Show solution" ends the attempt. |
| P4 | Three days later, the concept is due | A different exercise on the same concept: e.g. "This aggregation returns the wrong totals: fix it" with fresh data. |
| P4b | Menu bar shows "Review 12 · Practice 3" | Review opens the card session as today; Practice opens the coding session with the 3 due exercises. They don't block each other. |
| P5 | Open Skills | Concepts grouped by library or topic, each with evidence chips (Recall, Understand, Implement, Debug, Trace, Solve) coloured by strength, weak spots first, and "Practice weakest". |
| P6 | Explain on a paragraph | A plain explanation for a developer, an example, and a diagram if the concept is a flow. |
| P7 | Mock interview on "TypeScript" | Five questions mixing concepts you've practised: two conceptual (typed answer, rubric feedback), one tracing, one coding problem, one design follow-up. A summary of readiness per area. |

## 5. Functional requirements

### R1 From selection to practice

| ID | Requirement |
|---|---|
| R1.1 | Action bar: **Speak**, voice switcher, **Save** (cards), **Explain**, **Practice**, preview. Explain and Practice need 15+ words and are disabled with a tooltip without a model key. |
| R1.2 | **Concept extraction:** the model names the concept(s) the passage teaches (`TypeScript · Array.reduce`), the language and libraries, and a one-line definition. **Language choice:** the passage's language if a runner for it is ready; otherwise the **default language**, one global setting (default TypeScript; choices are the runners that are ready), when the concept is language-neutral; otherwise Practice offers flashcards and teach-back and says which runner would be needed. It reuses an existing concept name when it matches (same rule as the knowledge graph), so practising from another page adds to the same concept. |
| R1.3 | **Explain:** a popover answer in Markdown: what it is, when to use it, a minimal example, a common mistake; a Mermaid diagram when the concept is a sequence, flow, state or structure (rendered offline, R6.4). Save turns it into notes for the concept. |
| R1.4 | Practice also works from a lesson in the review window and from the Skills view, and from the local API (`POST /v1/practice {"text": …}`). |

### R2 Challenge specs and the exercises derived from them

| ID | Requirement |
|---|---|
| R2.1 | **Spec** (JSON, generated through the provider interface with a schema): `language`; title; task (Markdown, 2–6 sentences, a realistic scenario); `setup` code (imports, sample data built in code, no files or network); function signature and starter code; `reference` solution; `tests` (5–12, each a call plus expected value written with the runner's small `check(actual, expected)` helper; at least 2 visible, edge cases among the hidden); `blanks` (1–3 line ranges of the reference that carry the concept); `bugs` (3–5 candidate mistakes, each a line-range replacement plus a one-line description of the mistake); difficulty 1–5; concept IDs; three hints; a short explanation of the solution. For SQL the "setup" is a schema plus seed rows, the reference is a query, and tests compare result tables (order-insensitive unless the task says ORDER BY). |
| R2.2 | **Verification before showing:** run setup + reference + all tests in the runner; also run setup + starter (it must *fail* at least one test, or the exercise is trivial). On failure, send the error back once for repair; if it fails again, drop the spec and say "Couldn't make a reliable exercise from this; try a longer passage." Target: 90% of specs verified at the first or second try. |
| R2.3 | **Derived exercises, language-agnostic** (no extra model calls unless noted; nothing is parsed per language, everything is checked by running it): **Completion**: blank one of the spec's `blanks`; verified by checking the reference still passes (trivially) and the blanked version fails. **Debugging**: apply each candidate in `bugs`; keep only those that compile and fail ≥1 test with a visible symptom (wrong value, not a crash in setup); show one. When none survive, ask the model for more once. **Tracing**: pick a test input, *run* the reference, ask for the printed result or value (multiple choice with distractors taken from the surviving bugs' real outputs, or typed). **From scratch**: the spec with only the signature. **Harder variant**: a new spec seeded with the old one ("more fields, a filter, a second aggregation"), verified the same way. |
| R2.4 | **Fresh data on review:** specs build setup data from a seed the runner passes in (each runner exposes a seeded `rand()`), so a review of the same exercise uses different numbers and the answer can't be memorised. Expected values are recomputed by running the reference on the new data. |
| R2.5 | **Teach-back** (extends the existing own-words card): "Explain to a colleague why you group before aggregating", graded by the existing rubric grader; optional "order the steps" or "label the diagram" variant from the Explain diagram. |
| R2.6 | **Flashcards and multiple choice** stay as they are, attached to the concept. |

### R3 Language runners

| ID | Requirement |
|---|---|
| R3.1 | **One `Runner` interface** for every language: `prepare()` (warm up), `run(spec part, user code, tests, seed) → RunResult`, `cancel()`, plus metadata (language id, file extension, editor mode, the `check` helper and seeded `rand` it provides, availability and how to install). `RunResult` is the same JSON for all: per test pass/fail, expected, actual (printed form, truncated), error type/message/line mapped back to the user's code; compile or type errors with lines; stdout/stderr (truncated at 20 KB); time taken. The spec writer, verifier, exercise factory and Practice window only see this interface. |
| R3.2 | **Shared rules:** each run starts fresh (no state carried over); setup, then the user's code, then the tests, each test isolated so one exception doesn't hide others; 5 s limit per run (killed and restarted, with "Your code took too long: infinite loop?"); 256 MB memory; no network; no access to your files. |
| R3.3 | **TypeScript / JavaScript (first).** JavaScriptCore in-process (`JSContext` on a dedicated thread, a new context per run), with a bundled TypeScript compiler (`typescript.js`, pinned) that type-checks in `strict` mode and then transpiles. **Type errors block running**, like a compile error: the results list each error with its line and nothing executes until they're fixed. The compiler lives in its own long-lived context with a warm language service (so checks after the first are fast); only the execution context is new per run. Because of this, verification (R2.2) also requires the reference, the starter, the tests and every kept bug to type-check: a bug must be a wrong *behaviour* the tests catch, not a type error. Standard ECMAScript library only (no Node APIs, no `fetch`; `console.log` is captured). Timeout by running in a separate `JSVirtualMachine` whose thread is abandoned and recreated, or via a watchdog that terminates execution. Target: first run under 2.5 s (compiler and `lib` warm-up, started in the background when the Practice window opens), then under 500 ms including the type check. |
| R3.4 | **Go (second).** Uses the `go` toolchain when installed (detected in `PATH`, `/usr/local/go`, Homebrew); if missing, the Practice window explains and offers to open the official installer. Each run writes `main.go` and a generated `_test.go` into a temp module and runs `go test -json` under `sandbox-exec` (no network, writes only to the temp folder and Go's build cache). Results come from the `-json` stream. Target: under 2 s with a warm build cache. **The official toolchain is required**; there is no bundled interpreter. Without it, Go passages offer flashcards and teach-back, or an exercise in the default language when the concept isn't Go-specific. |
| R3.5 | **SQL (after the first two).** The SQLite built into macOS, in-process via its C API: a new in-memory database per run, setup creates and seeds tables, the user's query runs read-only against it (`sqlite3_db_config` defensive mode, a progress handler for the time limit). Tests compare result tables; the diff shows missing and extra rows. Exercises: write the query, fix the query, predict the result, complete the clause. |
| R3.6 | **Python (later).** Pyodide (CPython in WebAssembly, with numpy and pandas, about 30–40 MB) in a hidden WKWebView worker served through a custom URL scheme, offline, downloaded on first use like the voices. For data-science docs. |
| R3.7 | Runners are checked by fixture specs (one per runner: pass, fail, compile error, timeout, output limit) driven headlessly from `swift run HoverReadChecks`. |

### R4 Practice window

| ID | Requirement |
|---|---|
| R4.0 | **Practice is a session next to Review.** Menu: "Review (12 due)…" stays as today; a new "Practice (3 due)…" opens the Practice window with its own queue, session length and progress. The menu bar badge and the local API report both counts. Review sessions keep cards and multiple choice; Practice sessions hold coding exercises (completion, tracing, debugging, from scratch, variants) plus teach-back. A card answered badly in Review can suggest "Practice this concept". |
| R4.1 | Left: task (Markdown), visible tests, hints. Right: code editor (CodeMirror 6 in a web view: highlighting for the exercise's language, indentation, bracket matching, ⌘↩ to run, ⌘/ to comment), then results. Light and dark like the review window. |
| R4.2 | Results: per test row ✓/✗, expected vs actual side by side with the difference marked, the error with a link to its line; "All N tests passed" with the time taken. |
| R4.3 | After passing: the reference solution and explanation, a "rate how hard that was" (Again/Hard/Good/Easy, preselected from hints used and attempts), and **Next**: the next rung for this concept or the next due exercise. |
| R4.4 | **Feedback on a failing attempt** (optional, model): "Explain my mistake" sends the task, your code and the failing test output (not the page) and returns a hint-level nudge, never the full solution. |

### R5 Concepts, evidence and scheduling

| ID | Requirement |
|---|---|
| R5.1 | **Concept**: id, name, area (language/library/topic), definition, sources (lessons, URLs), specs, and per activity an **evidence record**: attempts, successes, last result, FSRS state. |
| R5.2 | **Scoring per attempt:** tests passed share × hint penalty (−20% per hint) × first-try bonus; a shown solution counts as a failure. Teach-back uses the rubric score. The result feeds FSRS for that (concept, activity). |
| R5.3 | **The ladder:** Exposure → Recall → Completion → Tracing → Debugging → From scratch → Harder problem → Teach-back. A concept moves up when the activity below is "good" (stability ≥ 7 days or two successes in a row); a failure moves the next session down one rung. |
| R5.4 | **What's due:** FSRS due dates per (concept, activity). Recall activities are due in Review; coding and teach-back activities are due in Practice. Within a session, exercises are interleaved across concepts (no two on the same concept in a row) and capped at the session length you pick (10/20/30 min, estimated per kind). |
| R5.5 | Existing lessons migrate: each becomes a source; its cards attach to concepts named by the knowledge graph, or to a concept named after the lesson. |

### R6 Skills view

| ID | Requirement |
|---|---|
| R6.1 | Concepts grouped by area, each with evidence chips (Recall · Understand · Implement · Debug · Trace · Solve · Communicate) in four strengths (none, weak, building, strong) from FSRS retrievability and last results. |
| R6.2 | **Weaknesses:** concepts with a large gap between recall and implementation ("you know what groupby does but haven't used it"), repeated debug failures, fading strong skills. "Practice weakest" starts a session from these. |
| R6.3 | **Recommended next**, per concept, from the ladder (R5.3). |
| R6.4 | Diagrams render with a bundled Mermaid (offline) in the Explain popover, the concept page and Obsidian notes (which render Mermaid natively). |
| R6.5 | Obsidian: concept notes gain an evidence table, solved specs (task + your final solution in a folded callout) and diagrams. |

### R7 Interview practice (basic, last)

| ID | Requirement |
|---|---|
| R7.1 | A session on an area or a list of concepts: 5 questions mixing conceptual (typed answer, rubric), tracing, one coding problem (a verified spec at difficulty 3–4, 20 min timer), one follow-up ("how would this scale to 100M rows?"). |
| R7.2 | Feedback per answer and a summary per area: correctness, clarity, completeness; it adds Communicate evidence to concepts. |
| R7.3 | **Spoken answers (later):** push-to-talk on the microphone, transcribed on the Mac (Apple's on-device recognizer, or Parakeet from the shelved Listen Along work), then graded as text; delivery notes (length, filler) are informational only. |

### R8 Models and privacy

| ID | Requirement |
|---|---|
| R8.0 | **Swappable provider.** Every model call (Practice, Explain, grading, and the existing cards, grading, knowledge graph and skim) goes through one `LLMProvider` interface: `generate(system, prompt, jsonSchema?, tier) → text or JSON`, with `tier` = fast (extraction, hints) or strong (specs, interview grading). A provider is an adapter that maps this to its API (Gemini `generateContent` with `responseSchema`; later OpenAI-compatible `chat/completions` with `response_format`, which also covers OpenRouter and local servers such as LM Studio or Ollama; Anthropic Messages with a tool schema). Where a provider can't enforce a schema, the adapter validates the JSON and asks once for a repair. |
| R8.0b | **Settings:** provider, base URL (for OpenAI-compatible), model per tier, and an **API key per provider** in the Keychain (`HoverRead.<provider>`; the existing `GEMINI_API_KEY` item and environment variable keep working). A "Test" button makes one tiny call. **v1 ships only the Gemini adapter**; the current Gemini callers move behind the interface in M1 with no change in behaviour. |
| R8.1 | Sent to the configured provider (Gemini by default): the selected passage (Practice, Explain), your code and failing output ("Explain my mistake"), your typed answers (grading, interviews). Never sent: other pages, lessons you didn't practise, files. Listed in the README's Privacy section, with a one-time notice on first Practice. |
| R8.2 | Code runs only in a runner (R3); it has no network and no access to your files. Nothing you run is sent to the provider unless you press "Explain my mistake". |
| R8.3 | Specs, attempts and solutions are stored locally (`Application Support/HoverRead/practice/`), exportable as JSON and to Obsidian. |

## 6. Non-functional requirements

| Area | Target |
|---|---|
| Selection → challenge on screen | p50 under 10 s, p90 under 20 s (generation + verification) |
| Verified specs | ≥ 90% within one repair; 0 shown specs whose reference fails |
| Run time (TypeScript, incl. strict type check) | first run ≤ 2.5 s, then ≤ 500 ms on the M2 |
| Run time (Go, warm cache) | ≤ 2 s |
| Run time (SQL) | ≤ 100 ms |
| App size | +12–15 MB (TypeScript compiler, CodeMirror, Mermaid). Go uses your toolchain; Pyodide is a later on-demand download. |
| Memory | Practice window open: ≤ 250 MB extra; released on close |

## 7. Architecture

```
                         LLMProvider ◄── GeminiAdapter (v1) · OpenAI-compatible · Anthropic (later)
                              ▲  (also used by cards, grading, graph, skim)
Selection ─► ConceptExtractor ┤
                    │         │
                    ▼         │
            SpecWriter (JSON schema) ─► SpecVerifier ─► Runner registry
                    │ verified spec          ▲            ├─ TypeScriptRunner (JavaScriptCore + tsc)
                    ▼                        │ runs       ├─ GoRunner (go test -json, sandbox-exec)
            ExerciseFactory: completion (blanks) · debugging (bugs) · tracing · scratch · variant
                    │                                     ├─ SQLRunner (SQLite in memory)
                    ▼                                     └─ PythonRunner (Pyodide, later)
     Review window (cards)    Practice window (CodeMirror) ─► attempt ─► Scoring ─► FSRS per (concept, activity)
              └──────────────── shared concept store ──────────────────────┘
                                                        Skills view · Obsidian · next exercise
```

- **Per-runner harness** (small, shipped with the runner): the `check` helper, seeded `rand`, test isolation, output capture and the `RunResult` JSON. No per-language parsing or mutation code: derivation is driven by the spec's `blanks` and `bugs` and confirmed by running (R2.3).
- **HoverReadCore (Swift, pure):** spec model and validation, applying blanks and bugs as line-range edits, scoring, ladder, scheduling per activity, skills aggregation, the provider request model (adapters' body building and parsing are pure and tested), Markdown/Obsidian rendering.
- **No new Swift packages.** JavaScriptCore and SQLite are system frameworks. Web assets (TypeScript compiler, CodeMirror, Mermaid; Pyodide later) are vendored with pinned versions and checksums, like `ptts`.

## 8. Milestones

| Milestone | Scope | Done when |
|---|---|---|
| M0 Spike (2–3 days) | `LLMProvider` + Gemini adapter; TypeScript runner in JavaScriptCore with the bundled compiler (timeouts, timings on the M2); spec generation + verification on a **mixed tuning set** of ~30 passages from any topic (see below) | Verified-spec rate, derived-exercise survival rate and timings measured; go/no-go on JSC |
| M1 Challenge loop (TypeScript) | Existing Gemini callers moved behind `LLMProvider`; provider settings and per-provider keys; Practice button, concept extraction, spec + verification, Practice window and menu item next to Review, run, hints, solution, saved attempts | P1–P3 |
| M2 Derived exercises + Practice sessions | Completion, tracing, debugging (from `bugs`), from scratch, harder variant; FSRS per activity; Practice due count and sessions | P4, P4b |
| M3 Skills | Concepts, evidence, ladder, weaknesses, recommendations, migration of lessons, Obsidian | P5 |
| M4 Go runner | Toolchain detection and install prompt, `go test -json` under `sandbox-exec` | P1b (Go) |
| M5 SQL runner | SQLite in memory, table diffs, query exercises | P1b (SQL) |
| M6 Explain + diagrams | Explain popover, Mermaid rendering, teach-back with diagrams | P6 |
| M7 Interviews | Typed mock interviews; spoken answers if a spike on mic ASR is good | P7 |
| Later | Python runner (Pyodide on demand); more provider adapters (OpenAI-compatible, Anthropic) | — |

**Tuning set.** Topics can be anything, so the set is deliberately mixed rather than a few chosen areas: ~30 real passages spread across kinds of source (API reference, tutorial prose, blog post, spec/RFC, Stack Overflow answer, book excerpt) and kinds of concept (a library call, a language feature, an algorithm, a data structure, a design pattern, a concurrency idea, something not codeable at all such as a history paragraph). Each passage records the expected outcome (exercise language, or "no exercise: offer cards"). It grows from "Report a bad exercise" (§10) and is re-run whenever prompts or the model change; results go to a local report, like the skim fixtures.

## 9. Success metrics (local)

- Share of practised concepts with Implement evidence after 2 weeks (target: most of them, versus Recall only today).
- Verified-spec rate and generation time (§6).
- Exercises abandoned before the first run (signals bad tasks); hint use per kind.
- Whether you keep doing sessions: sessions per week over the first month.

## 10. Risks

| Risk | Mitigation |
|---|---|
| Generated tasks that are wrong, vague or trivial | Execution-verified specs (R2.2); starter must fail; "Report a bad exercise" deletes it and logs the spec for prompt tuning. |
| The passage needs a library no runner has (e.g. React, torch, a Node API) | Write the exercise in plain language features where the concept allows (a reducer, not a component); otherwise say so and offer flashcards/teach-back. |
| JavaScriptCore can't be interrupted cleanly on an infinite loop | Spike in M0; fallbacks are a watchdog that terminates the context's VM, or running JSC in a helper process that is killed. |
| Go not installed | Clear install prompt with the official installer; TypeScript and SQL work without it; Go passages fall back to cards or the default language. |
| Untrusted code | JSC context without host APIs; SQLite in memory and read-only for user queries; Go only under `sandbox-exec`; no network, timeouts everywhere. |
| Provider differences (schema support, quality) | Adapters validate and repair JSON; the tuning set is run per provider/model before it's offered; Gemini stays the default. |
| Model cost and latency | One spec call per concept, derived exercises are free; the fast tier for extraction, the strong tier only for specs. |
| Too many concepts from casual highlighting | Concepts are created only by Practice/Save, merged by name; unpractised ones fade from the Skills view. |
| Scope creep toward an IDE or LeetCode clone | Exercises stay small and tied to what you read; no judges, no leaderboards. |

## 11. Decisions and open questions

Decided (2026-12-17):
1. **Model:** Gemini only for now, behind a swappable `LLMProvider` with a key per provider (R8.0).
2. **Languages:** not Python-first. TypeScript first (JavaScriptCore), Go second, SQL after; Python later and downloaded on demand (R3).
3. **Practice sits next to Review**, with its own window, menu item and due count (R4.0).
4. **Prompt tuning:** any topic; a mixed tuning set (§8).
5. **SQL:** after the first languages (M5).
6. **Go requires the official toolchain**; no bundled interpreter (R3.4).
7. **TypeScript type errors block running**, like a compile error in Go (R3.3).
8. **One global default language** for language-neutral concepts (R1.2).

No open questions remain; the M0 spike may raise new ones.
