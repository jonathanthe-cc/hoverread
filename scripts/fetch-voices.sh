#!/bin/zsh
# Downloads the Phonon voice catalog (Apache-2.0) for the languages the 40m multilingual
# model speaks (en, fr, de, es, pt) into models/phonon-voices, so speech stays offline.
set -euo pipefail
ROOT="${0:A:h:h}"
DEST="$ROOT/models/phonon-voices"
REV=48cc4f312168a83651a71485b58640f09ad4bc36   # catalog revision pinned by ptts 0.9.0
mkdir -p "$DEST"

hf() { uvx --from huggingface_hub hf "$@"; }
hf download gradium/phonon-voices voices.jsonl README.md --revision "$REV" --local-dir "$DEST" >/dev/null

FILES=("${(@f)$(python3 -c '
import json, sys
for line in open(sys.argv[1]):
    v = json.loads(line)
    if v.get("language") in {"en", "fr", "de", "es", "pt"}:
        print(v["filename"])
' "$DEST/voices.jsonl")}")

hf download gradium/phonon-voices "${FILES[@]}" --revision "$REV" --local-dir "$DEST" >/dev/null
rm -rf "$DEST/.cache"
echo "${#FILES} voices → models/phonon-voices"
