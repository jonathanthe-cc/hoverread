# HoverRead 1.0 Developer Learning — Product Requirements Document

| | |
|---|---|
| Status | Draft v0.5 (2026-12-17). Practice isn't built; the first Review changes (§3.3) are. **v0.5:** Go joins Python in the first release. **v0.4:** seven learning principles now decide how Practice and Review work (§3); Python first; smaller first release. v0.3: TypeScript type errors block running, Go needs the official toolchain. v0.2: swappable model provider, pluggable language runners, Practice as its own session next to Review. |
| Builds on | [PRD-review.md](PRD-review.md) |
| Platform | macOS 15+ on Apple silicon |

## 1. Summary

HoverRead turns what you read into things you can **recall and use**. Highlight a paragraph about `groupby()` anywhere on screen and choose **Practice**: the passage is put away, and you get a small problem to solve in Python or Go. You try it before being shown how, say how sure you are, and run it against tests on your Mac. Then you explain the idea in your own words. Days later it comes back as a different problem, mixed in with other topics and without saying which concept it needs.

Rereading, highlighting and cramming feel productive because the material becomes familiar, but familiarity isn't recall. HoverRead already makes reading easier; Practice is the part that makes it stick.

## 2. What decides the design

1. **The learning principles come first (§3).** When a feature is more comfortable but teaches less (showing the passage, a worked example up front, rating yourself), the principle wins.
2. **One verified challenge, many exercises.** The model writes one **spec**: setup data, a reference solution, tests, the lines worth blanking and candidate bugs. HoverRead **runs** the reference against the tests before showing anything and discards specs that fail. Completion, debugging and tracing exercises are derived from that spec and checked by running them, so the model isn't trusted to be right (R2).
3. **Python and Go from the start.** Python is the language the reader uses most; Go is the one they want to learn. Both run as separate sandboxed processes behind one interface (R3), so neither needs a bundled compiler. Two languages also test early that specs and exercises don't depend on one.
4. **Small first release.** One challenge, solved through the full learning loop, then spaced and mixed sessions. Skills view, more languages, diagrams and interviews wait until Practice is used regularly (§9).
5. **Reuse what exists.** FSRS (`ReviewSchedule`), the own-words grader, Ask Gemini's Explain, the local API and the Obsidian sync are already in the app.

## 3. Learning principles

Each principle is a rule the app follows, not advice shown to the reader.

| Principle | What it means here | Requirements |
|---|---|---|
| **Retrieval** (the most important) | You answer from memory. The passage is hidden while you work, and looking at it counts as help. | L1 |
| **Spacing** | Nothing counts as learned on the day you read it. Reviews come back after a gap, and repeating early earns little. | L2 |
| **Interleaving** | Sessions mix concepts and exercise types, and don't say which concept a problem needs. | L3 |
| **Elaboration** | After solving, you explain why it works and connect it to something you already know. | L4 |
| **Generation** | You try before being shown how. Getting the first try wrong is expected and costs nothing. | L5 |
| **Reflection** | A session ends with what went well, what didn't and what you'd change. The next session starts with that. | L6 |
| **Calibration** | You say how sure you are *before* seeing the result. Tests decide what you know, not your own rating. | L7 |

### 3.1 The loop for one exercise

```
 passage hidden ─► 1 Try ─► 2 How sure? ─► 3 Run the tests ─┬─ pass ─► 5 Explain why ─► 6 Compare solutions ─► comes back after a gap
   (retrieval)   (generation) (calibration)   (calibration)  │         (elaboration)                         (spacing)
                    ▲                                        │
                    └──────────── 4 Hint, then try again ◄───┘ fail
```

A session is several of these, mixed across concepts (interleaving), and ends with a short reflection.

### 3.2 Rules

| ID | Requirement |
|---|---|
| **L1 Retrieval** | |
| L1.1 | The passage, its page link and the lesson summary are hidden from the moment an exercise opens until it is solved or given up. **Peek at the passage** is available after a first try and counts as a hint. |
| L1.2 | A reviewed exercise starts from an empty answer, never from your previous solution. Earlier solutions appear only afterwards, next to the reference. |
| L1.3 | Every session includes recall without code as well: at least one own-words or fill-in question when one is due. |
| **L2 Spacing** | |
| L2.1 | Practising on the day you first meet a concept is logged but doesn't start its schedule. The first scheduled exercise is due the **next day** (the rule Review already uses), and FSRS spreads it out from there. |
| L2.2 | Repeating something less than a day after its last review barely changes its strength (already true in `ReviewSchedule`). The window says so: "Too soon to count for much. It's due Thursday." |
| L2.3 | No "practise everything now" button, and no streaks or counts that reward cramming. |
| **L3 Interleaving** | |
| L3.1 | Within a session, no two exercises in a row use the same concept or, when there is a choice, the same exercise type. Concepts that are easy to confuse (`merge` / `join` / `concat`) are placed close together on purpose. |
| L3.2 | **The exercise doesn't name its concept.** The title and task describe the problem ("Total sales by region"), never the tool ("Use groupby"). The app checks the title, task, visible tests and starter code for the concept's name and aliases, and asks the model for a rewrite when they leak. The concept is shown after the answer. The first hint names the approach. |
| L3.3 | Choosing a focus ("Practise joins", the weakest concepts, an interview area) still mixes in other due concepts, at least one exercise in three. If only one concept is due, the session is short and says why. |
| **L4 Elaboration** | |
| L4.1 | After passing, one short question: why the approach works, when it would be the wrong choice, or how it relates to a concept you already practised ("How is this different from `pivot_table`?"). One or two sentences, graded by the existing own-words grader. |
| L4.2 | The related concept is one you have practised before, so new ideas attach to known ones. With none yet, the question asks for an example from your own work. |
| L4.3 | It can be skipped. Skips are recorded, and the question comes back at the concept's next review. |
| **L5 Generation** | |
| L5.1 | A first meeting starts with **your own attempt from scratch**, not a completion exercise, an explanation or an example. |
| L5.2 | Hints and "Show solution" unlock after one real try: a run, or one line on what you would attempt. "I have no idea" is an acceptable line, so nobody gets stuck. |
| L5.3 | Failing a first meeting lowers no score. After two failed runs, HoverRead offers the same problem as **completion** (most of the solution, with the key lines blank). |
| L5.4 | "Show solution" is followed by writing it again from memory with the solution hidden. It is still logged as not solved. |
| **L6 Reflection** | |
| L6.1 | A session ends with three short fields: **What went well? What didn't? What will you change next time?** They sit next to the facts: what you solved, where you needed hints, and where you were sure but wrong. All are optional; leaving all three empty takes one key. |
| L6.2 | The next session opens with your last "what will you change" line. |
| L6.3 | Reflections stay on the Mac and are also saved to HoverRead's Notes, tagged "reflection". They are never sent to a model. |
| **L7 Calibration** | |
| L7.1 | Before the first run of each exercise, and before checking a Review card, you pick **Guessing / Fairly sure / Sure** (one key). |
| L7.2 | The result shows both: "You were sure. 2 of 6 tests failed." **Sure but wrong** brings the concept back sooner and puts it first among weak spots. |
| L7.3 | There is no "how hard was that?" rating for code. The schedule uses test results and hints only. |
| L7.4 | After 10 or more answers, HoverRead shows how well your confidence matches your results: "When you said *Sure*, you were right 14 of 20 times." |

### 3.3 Changes to the existing Review

Review already does retrieval (fill-in, multiple choice, own words) and spacing (FSRS, first review the next day). Three things in it worked against these principles:

| ID | Before | Now (built) |
|---|---|---|
| L8.1 | A session goes lesson by lesson, so all cards about one page come together. | Cards of due lessons are mixed, two or three lessons at a time, never two in a row from the same lesson while others have cards left. A lesson is scored when its last card is answered, so leaving a long session keeps the lessons already finished. The page's name is hidden when it contains the answer. |
| L8.2 | Lesson tiles on Home show the summary, even when the lesson is due. | The summary of a due lesson is hidden until it is reviewed. |
| L8.3 | "From your reading today" shows passages to reread. | "Do you remember?" shows sentences with the key term blanked; click to reveal. Lessons due now are left out, so the strip doesn't give away their answers. |

Still to come (M3b): Review cards get the confidence keys (L7.1), and Review sessions end with the reflection (L6.1).

## 4. Goals and non-goals

### Goals
1. From any suitable selection, a runnable, verified coding exercise, made in the background (about 2 minutes, §8) and announced when ready.
2. Every exercise follows the loop in §3.1.
3. Grade code by running it, and explanations against key points.
4. Bring concepts back after a gap, as different exercises, mixed with others.
5. Show what you can do without help, and how well your confidence matches it.
6. Keep the reading features as they are.

### Non-goals (v1)
- Languages other than Python and Go (SQL is next; TypeScript is later).
- Model providers other than Gemini.
- Letting exercises install packages or use the network; multi-file projects.
- Judges, leaderboards, streaks, sharing.
- An IDE. The editor is for 5–40 line answers.

## 5. Scenarios

| # | Scenario | Expected result |
|---|---|---|
| P1 | Highlight a paragraph on pandas `groupby`; Practice | "Making an exercise"; about 2 minutes later a card says it's ready, with **Start now** and **Later**. Start now opens the Practice window without the passage: "Total sales by region", sample data, a starter function, visible and hidden tests. Nothing mentions `groupby`. |
| P1b | Highlight a paragraph on Go's slices or `sync.WaitGroup`; Practice | The same loop in Go. If Go isn't installed, the window says so and links to the official installer. |
| P2 | Write an answer, press ⌘↩ | It asks how sure you are, then runs in about a second. Each test shows pass or fail, expected and actual values, and errors with their line. |
| P3 | Wrong first try | No penalty. Hints are now available: the approach, then how to call it, then nearly the line. After two failed runs, it offers the problem as completion. |
| P4 | All tests pass | "Why group before aggregating instead of looping over the rows?" You answer in a sentence or two, then see the reference next to yours and the concept's name. It is due tomorrow. |
| P5 | The next day, 5 exercises are due | A mixed session: fix a wrong join, predict an output, write an aggregation with new data, and so on. None says which concept it needs. |
| P6 | You said *Sure* and failed | The result says so, and the concept comes back sooner. |
| P7 | The session ends | What you solved, where you needed hints, where you were sure but wrong, and three short reflection fields. The next session starts with what you said you'd change. |
| P8 | Highlight a paragraph that isn't about code | No Practice button. Save for review makes cards as today. |
| P9 | Press Practice again an hour later | It works, and says it is too soon to count for much. |

## 6. Functional requirements

### R1 From selection to practice

| ID | Requirement |
|---|---|
| R1.1 | The action bar gains one button, **Practice**, shown only when the selection has 15+ words and looks like it is about code (checked on the Mac: code names, code blocks, a documentation site). The other buttons stay as they are. Without a Gemini key, it explains how to add one. |
| R1.2 | The model names the concept the passage teaches (`pandas · groupby`), its aliases, the language and libraries, and a one-line definition. It reuses an existing concept name when one matches, so practising from another page adds to the same concept. |
| R1.3 | **Language:** the passage's own language when it is Python or Go. A language-neutral passage (an algorithm, a data structure) uses the **default language**, one setting: Python unless you change it, so you can switch to Go while studying it. For a passage about another language, HoverRead says it can't make an exercise yet and offers cards. |
| R1.4 | **Explain** is Ask Gemini's existing prompt, adjusted for code: what it is, when to use it, a small example, a common mistake. When Practice is possible, the panel suggests trying first (L5). |
| R1.5 | Practice also starts from a lesson in Review and from the local API (`POST /v1/practice {"text": …}`). |

### R2 Specs and the exercises derived from them

| ID | Requirement |
|---|---|
| R2.1 | **Spec** (JSON with a schema): language; concept and aliases; title; task (2–6 sentences, a realistic situation, without naming the concept, L3.2); `setup` code (imports, sample data built in code); function signature and starter; `reference` solution; 5–12 `tests` (at least 2 visible, edge cases hidden); 1–3 `blanks` (the lines that carry the concept); 3–5 `bugs` (a replacement for a line range, plus what the mistake is); three hints (approach, call, nearly the line); an explanation; one or two elaboration questions with key points (L4); difficulty 1–5. |
| R2.2 | **Verified before showing.** The reference passes every test; the starter fails at least one; the concept's name doesn't leak (L3.2). On failure, the error goes back to the model once. If it fails again, the spec is dropped: "Couldn't make a reliable exercise from this; try a longer passage." |
| R2.3 | **Derived exercises:** **From scratch** (signature only). **Completion** (a blank from `blanks`; the blanked version must fail). **Debugging** (a bug that runs but fails at least one test with a visible wrong result; only bugs that do are kept). **Tracing** (what does this print? The answer comes from running it, and wrong options from the bugs' real outputs). **Harder variant** (a new spec based on the old one, verified the same way). |
| R2.4 | **New data on review.** Setup builds its data from a seed, so the numbers change and the answer can't be memorised. Expected values come from running the reference on the new data. Verification uses several seeds. |
| R2.5 | **Report a bad exercise** deletes it and keeps the spec locally for prompt tuning. |

### R3 Language runners

| ID | Requirement |
|---|---|
| R3.1 | One `Runner` interface: prepare, run (spec part, user code, tests, seed), cancel. The result has the same shape for every language: per test pass/fail, expected and actual (truncated); error type, message and line in the user's code; output (up to 20 KB); time taken. |
| R3.2 | **Shared limits:** a new process per run; 5 s, then killed ("Your code took too long. Is there an infinite loop?"); no network; no access to your files; one failing test doesn't hide the others. |
| R3.3 | **Python (first).** CPython 3.13 in a separate process under `sandbox-exec`: network denied, starting other programs denied, `/Users` and `/Volumes` unreadable except the run folder and HoverRead's own Python, writes only to the run folder. HoverRead installs its own copy with `uv` (Python, numpy, pandas; about 200 MB) on first use, after asking, so your projects' environments aren't touched. Without `uv`, it shows how to install it. |
| R3.4 | **Memory:** macOS refuses Python's memory limits, so HoverRead watches the process and kills it above 512 MB. |
| R3.5 | **Python checks:** only syntax errors stop a run; there is no type checking. The test helper compares DataFrames and Series (values and index), floats with a tolerance, and plain values exactly. |
| R3.6 | **Go (also first).** Uses the official toolchain, found in `PATH`, `/usr/local/go` or Homebrew; HoverRead never installs it itself. Compiling needs to start other programs, so a run has two steps: **build** the test program (network denied, writes only to the run folder and HoverRead's own Go build cache), then **run** it under the same strict sandbox as Python. Standard library only. Compile errors, including unused variables and imports, stop the run and are shown with their line. Tests run in HoverRead's own small harness, without the race detector (§8). |
| R3.7 | **SQL (next).** The SQLite built into macOS: a new in-memory database per run, with the user's query read-only. Tests compare result tables, ignoring row order unless the task asks for one. |
| R3.8 | **Later: TypeScript.** It runs in JavaScriptCore with a bundled compiler, and type errors block running; keep the app signed **without** the JIT entitlement, because with it the time limit didn't stop an infinite loop (§8). |
| R3.9 | Each runner has fixture checks in `HoverReadChecks`: pass, fail, syntax or compile error, timeout, too much output, too much memory, blocked network and blocked files. |

### R4 Practice window and sessions

| ID | Requirement |
|---|---|
| R4.1 | Practice has its own window and menu item next to Review: "Review (12 due)…" and "Practice (3 due)…". The local API reports both counts. |
| R4.2 | Left: the task, visible tests, and hints once unlocked (L5.2). Middle: a code editor (CodeMirror 6 in a web view, bundled; ⌘↩ runs, ⌘/ comments), then results. Light and dark. |
| R4.2b | **Teacher** (optional third column, off by default): a chat on the fast model (`gemini-3.5-flash-lite`) that breaks ideas down into small, plain steps. It never gives the answer, a hint, the tool the exercise needs (until solved, or until you name it), or code for the task, and doesn't review your code. Its replies are checked on the Mac and replaced with a refusal if they contain a line of the reference or name the tool. It gets the task and the concept, never your code. Questions are counted, not scored as hints. |
| R4.3 | Results: a row per test, expected next to actual, errors linked to their line, and how the result compares with your confidence (L7.2). |
| R4.4 | After passing: the elaboration question (L4.1), then the reference next to your solution, the concept's name and source link, and when it comes back. |
| R4.5 | **Explain my mistake** (after a failed run) sends the task, your code and the failing output. It returns a nudge, never the solution. Counts as a hint. |
| R4.6 | You pick a session length (10, 20 or 30 minutes). A session is built by L3.1 and can be left at any time; finished exercises count. |
| R4.7 | The session ends with the reflection (L6.1). |

### R5 Concepts, scoring and scheduling

| ID | Requirement |
|---|---|
| R5.1 | **Concept:** a stable ID, name, aliases, area, definition, sources, specs, and an evidence record per activity (attempts, results, hints, confidence, schedule). |
| R5.2 | **Score per scheduled attempt:** the share of tests passed on the **first run**, or 0.75 of the final share if it only passes on a later run; minus 20% per hint or peek. A shown solution scores 0. First meetings aren't scored (L5.3). |
| R5.3 | Each (concept, activity) pair has its own `ReviewSchedule`, so recall can be strong while writing code is weak. *Sure but wrong* halves the next interval, to a minimum of one day. |
| R5.4 | **Which exercise comes next:** first meeting from scratch → completion if that failed, otherwise tracing or debugging → from scratch with new data → harder variant. Two successes in a row, at least a day apart, move up; a failure moves down one. |
| R5.5 | Due coding exercises go to Practice and due cards to Review. A card you get wrong in Review can offer "Practise this" when the concept has specs. |

### R6 Skills view (after v1)

| ID | Requirement |
|---|---|
| R6.1 | Concepts grouped by area, with strength per activity: Recall, Explain, Complete, Trace, Debug, Write. Strength comes only from results without help, at least a day after first reading. |
| R6.2 | **Weak spots first:** sure but wrong, then "you can recall it but haven't written it", then strong skills that are fading. |
| R6.3 | The calibration chart (L7.4) over time, and past reflections. |
| R6.4 | Existing lessons attach to concepts. Each concept gets a note in HoverRead's Notes with the evidence, your solutions and explanations (no Obsidian for Practice). |

### R7 Models and privacy

| ID | Requirement |
|---|---|
| R7.1 | Gemini only, with two model settings: the existing fast one, and a **strong** one for specs. Spec prompts and parsing stay apart from the network code, so another provider can be added later. |
| R7.2 | Sent to Google: the selected passage (Practice), names of concepts you've practised (matching and elaboration), your typed explanations (grading), your questions to the teacher with the exercise's task (R4.2b), and your code with its failing output (only for "Explain my mistake"). Never sent: other pages, files, reflections, confidence or scores. Listed in the README, with a one-time notice on first Practice. |
| R7.3 | Specs, attempts, solutions and reflections are stored in `Application Support/HoverRead/practice/`, exportable as JSON. |

## 7. Non-functional requirements

| Area | Target |
|---|---|
| Selection → exercise ready | in the background; about 2–3 minutes on `gemini-3.8-flash` (§8) |
| Verified specs | ≥ 90% within one repair; none shown whose reference fails |
| Concept name leaked in a shown exercise | 0 |
| Python run | ≤ 0.5 s without pandas, ≤ 1.5 s with it, after the first run |
| Go build and run | ≤ 2 s once the build cache is warm (to be measured in M0) |
| Confidence, elaboration and reflection | under 2 minutes of a 20-minute session |

## 8. What has been tested

Measured on 2026-12-17 on the development Mac with small throwaway scripts:

| Test | Result |
|---|---|
| Python in `sandbox-exec`: start-up | 0.02–0.03 s |
| pandas 3 `groupby` in the sandbox | 4.6 s the first time, then about 0.9 s |
| Network, home folder, other programs | all blocked |
| Killing an infinite loop | works |
| Setting a memory limit from inside Python | refused by macOS, hence R3.4 |
| Python 3.13 and pandas installed with `uv` | about 7 s, about 200 MB |
| TypeScript 5.9.3 in JavaScriptCore, no JIT | first check about 0.46 s, later under 10 ms |
| Stopping a JavaScript infinite loop | works without JIT, **hangs with the JIT entitlement**; uses a private Apple function |

### M0 results so far: can Gemini write reliable specs?

The set is `Tools/PracticeSet`: 15 Python passages, 14 Go, 3 with nothing to program. "Verified" means R2.2 passed, with at most one repair. Passages the model never answered (quota, time-out) aren't counted.

| Model | Python | Go | Nothing to program | Seconds per request (median) |
|---|---|---|---|---|
| `gemini-3.5-flash-lite` | 13 of 15 (87%) | 10 of 14 (71%) | 2 of 3 right | 15–20 |
| `gemini-3.8-flash` | 1 of 1 (14 unanswered) | **12 of 13 (92%)**, 11 on the first try | not run | 114 |
| `gemini-4-hydrogen`, mostly the earlier prompt | 4 of 5 (10 unanswered) | not run yet | 1 of 1 | 87 |

- **Flash-Lite is out.** It misses the 90% bar in both languages, and some exercises that pass still say how to solve them ("Use Add, Done, and Wait").
- **Go passes with `gemini-3.8-flash`, narrowly.** The miss was struct embedding, which the model said can't be practised. Fan-out wasn't answered. One more failure would put it below 90%.
- **Python isn't decided.** It needs a full run on `gemini-3.8-flash`. A second free key gave one exercise out of 15 passages: seven requests ran past 5 minutes and the other seven met the daily limit.
- **The numbers flatter.** The prompt and checks were tuned on the same passages, and most of the Go run used the version before the last fixes.
- **An exercise takes 2 to 3 minutes** with the stronger model, and several requests ran past the 5-minute limit, so exercises are made in the background (P1).
- **The free tier isn't enough for the stronger models.** They often answered "high demand" or not at all, and the failed tries seem to count towards the daily limit. Measure again with a paid key before relying on it.
- **A free key allows 20 requests a day** for each of the two stronger models: at most 20 new exercises, fewer with repairs.
- **Passing doesn't prove the concept was used.** A loop without goroutines passes the WaitGroup exercise. M1 should check the answer for the concept's blanks or ask, and always show the reference afterwards.
- **The leak check misses loose synonyms.** It looks for the tool's name and for aliases the solution calls; "pattern matching" in an exercise about `match` gets through.
- Checking a spec takes under 1 s in Python and typically 1–4 s in Go, where every bug is compiled.
- Go tests run in a small harness of HoverRead's own, not the `testing` package, so results have the same shape as Python's. The race detector isn't used.

### 8b. M1 as built

- The action bar's **</>** button appears for 15+ words that look like code (code names, keywords, a documentation site). It starts the exercise in the background; a card at the top right says when it's ready or why it couldn't be made. The menu shows "Practice… (n due)". `POST /v1/practice` does the same.
- The window lists what's due, being made, failed (with **Try again**) and coming back later. The default language for language-neutral passages is chosen there.
- The loop follows §3.1: confidence before the first run (keys 1–3), runs with new random data per attempt, hints and peek after a try or an "I have no idea" line, fill-in-the-blank offered after two failed runs, show solution then rewrite from memory, the explain-why question graded by Gemini, then the reference beside yours, the concept, and when it comes back.
- A passing answer that doesn't contain the blanks' key call or keyword (`wg.Add`, `groupby`, `defer`) gets a warning. When the blanks have none, there's no verdict.
- Not yet: Explain my mistake (R4.5), mixed sessions and reflection (M2), the Python M0 result.
- `HoverRead --practice-demo <record.json> --auto <folder>` walks an M0 exercise through the whole loop and saves a picture of each step. It ran on WaitGroup (Go) and nested comprehensions (Python).

### 8c. M2 as built

- **Sessions.** Home has a length (10, 20 or 30 minutes), a focus ("Mostly pandas", still one item in three from elsewhere) and **Start a session**. A session starts with a due why-question when there is one (L1.3), never puts two items of the same concept or kind side by side, keeps similar areas close, and says when it's short because few concepts are due. "End session" keeps what was finished.
- **Kinds.** Debugging starts from the reference with one of the bugs the tests catch. Tracing shows the solution and one call; its options are what the reference and the buggy versions really return when run, and the tests are hidden while you choose. The why-question also comes back alone, answered from memory and graded. Confidence comes first for every kind.
- **Ladder (R5.4).** Level 0 writes from scratch; two successes without help on different days move up to tracing and debugging (alternating), then from scratch again with new data, then a harder variant, which Gemini makes in the background from the passage and the solved exercise. A failure moves down one, and an unsolved try comes back as completion.
- **Schedules per activity (R5.3).** Each exercise keeps one schedule per kind (Write, Complete, Debug, Trace, Explain). The why-question's schedule decides when it returns on its own.
- **Explain my mistake (R4.5)** after a failed run: a nudge from the fast model, filtered like the teacher's replies, counted as a hint.
- **Reflection (L6).** The session ends with what you solved, where you needed help and where you were sure but wrong, then the three questions. The next session's start shows your last "change" line, and after 10 rated answers Home shows how your confidence matched your results (L7.4).
- Files written by M1 still load; new fields start empty.
- `--practice-demo a.json b.json c.json --session <folder>` runs a whole session with pictures. It ran on WaitGroup (tracing), defer (why-question) and maps (new).
- Each saved reflection is also a note in HoverRead's Notes, titled "Practice reflection" with the date and tagged "reflection" (L6.3).
- Not yet: the "weakest concepts" focus (L3.3), and relating the why-question to concepts practised before (L4.2).

## 9. Milestones

| Milestone | Scope | Done when |
|---|---|---|
| **M0 Spec test** (in progress: Go passes, Python still to run, §8) | `--practice passage.txt`: write a spec with Gemini, run and repair it in the Python and Go sandboxes, check for leaks. About 30 mixed passages. No UI. | Success rate and times measured **per language**. A language below 90% after prompt tuning doesn't ship; if neither passes, stop. |
| **M1 One exercise** (built, §8b) | Practice button, window, run, confidence, hints after a try, completion as the fallback, elaboration, saved attempts, next-day due date | P1–P4, P6, P8, P9 |
| **M2 Mixed sessions** (built, §8c) | Debugging, tracing and harder variants; new data per review; schedules per activity; interleaving; reflection | P5, P7 |
| **M3 Review changes** | Mixed cards, hidden summaries, questions instead of passages on Home (§3.3) | **Done, built first** |
| **M3b Review: confidence and reflection** | Confidence keys on cards (L7.1), reflection after a session (L6.1) | Shares its design with M1 and M2 |
| **M4 Skills** | Skills view, calibration chart, lessons attached to concepts, concept notes in Notes | R6 |
| **M5 SQL** | SQLite runner, table comparison, query exercises | R3.7 |
| Later, if used | TypeScript; diagrams in Explain; mock interviews with typed answers; other providers; a short quiz *before* reading an article | — |

**Passages for M0.** About 30 real ones: API reference, tutorials, blog posts, Stack Overflow answers, book excerpts. Python and pandas, Go (the tour, Effective Go, standard library docs), some language-neutral, and a few that can't become code. Each records the expected outcome (exercise, or "offer cards"). The set is rerun whenever prompts or the model change.

## 10. Success measures (local only)

- **Main:** share of concepts solved from scratch, without help, 7 or more days after first practising them.
- Calibration: the gap between *Sure* and the actual success rate narrows over the first month.
- Sessions per week over the first month.
- Exercises abandoned before the first run (a sign of bad tasks), and the share of elaborations and reflections skipped (a sign of too much friction).

Minutes spent and exercises completed are not success measures: they go up with cramming.

## 11. Risks

| Risk | Mitigation |
|---|---|
| **It feels hard, so you stop.** These methods feel slower than rereading. | Short sessions; no penalty on first tries; completion as a fallback; a one-line reason where it helps ("Trying first makes the answer stick better"). |
| Too many prompts around each exercise | One key for confidence, one question after passing, one reflection per session. All but confidence can be skipped. Watch the skip rates. |
| Hiding the concept makes a task vague | The task must say exactly what to return, and visible tests show it. |
| Too few concepts at the start to mix | Short sessions until there are three; mix exercise types and own-words questions. |
| Wrong, vague or trivial tasks | Verification by running; starter must fail; "Report a bad exercise"; M0 decides whether to go on. |
| Apple removes `sandbox-exec` (already deprecated) | It is behind the `Runner` interface. The fallback for Python is Pyodide in a web view; Go would need another sandbox. |
| A passage needs an unavailable library | Use the plain language when the concept allows; otherwise offer cards. |
| Scope grows toward an IDE or LeetCode | Exercises stay small and tied to what you read. |

## 12. Decisions

Made by the user (2026-12-17):
1. Learning follows the seven principles in §3.
2. Python is the language used most, rather than TypeScript. (Replaces v0.3's "TypeScript first, Python last".)
3. Practice sits next to Review, with its own window, menu item and due count.
4. Gemini only for now.
5. Go is in the first release, next to Python, because the user wants to study it. It needs the official toolchain.
6. The three Review changes in §3.3 come first.
7. If TypeScript is added, type errors block running.

Made by the user (2026-12-18), after seeing the flow:
1. A ready exercise offers both **Start now** and **Later**.
2. Two columns, plus an optional third for the teacher (R4.2b).
3. CodeMirror for the editor.
4. A free key's 20 new exercises a day is enough.
5. Practice doesn't use Obsidian: reflections (and later concept notes) go to HoverRead's own Notes.

Proposed, to confirm:
1. SQL after Python and Go; TypeScript later.
2. The skills view, diagrams and interviews come after Practice is in regular use.
3. The scoring numbers in R5.2 and R5.3, to be tuned from real use.
