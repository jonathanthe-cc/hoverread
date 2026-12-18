# Practice passages

Short excerpts for testing whether a model can turn what someone reads into a reliable exercise.
`expect` is the language the exercise should be in, or `none` when the passage has nothing to program.

```sh
.build/debug/HoverRead --practice-setup                                        # once: HoverRead's own Python
.build/debug/HoverRead --practice-set Tools/PracticeSet/passages.json /tmp/out  # sends the passages to Gemini with your key
```

Each excerpt links to its source: Python documentation (PSF License), pandas and NumPy documentation (BSD),
go.dev and pkg.go.dev (CC BY 4.0 / BSD), Wikipedia and MDN (CC BY-SA). Trimmed, otherwise unchanged.
