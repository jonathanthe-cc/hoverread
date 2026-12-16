# SelectionProbe

A throwaway menu bar tool that tests how well HoverRead can see highlighted text in the apps you use, before the real app is built. It stores **no selected text**: only per-app counts and timings.

## Build and run
```sh
./build-app.sh
open build/SelectionProbe.app
```
Grant **Accessibility** when asked (System Settings → Privacy & Security → Accessibility). The menu bar shows `HR ⚠︎` until it's granted.

## What it tests
| Trigger | What happens |
|---|---|
| Highlight text (drag, double or triple click) | Reads the selection through Accessibility and shows the result panel |
| Rest the pointer on a highlight for 350 ms | Shows the panel only if the pointer is inside the highlight's on-screen position |
| ⌥⌘R | Reads through Accessibility; if that finds nothing, falls back to ⌘C and restores your clipboard |

Panel dot colours: **green** = text and position found, **orange** = text but no position (hover can't work there), **yellow** = only ⌘C worked, **red** = nothing.

## Report
Menu → *Results by app* for a summary, or *Copy report as Markdown* for a table to paste into an issue.
