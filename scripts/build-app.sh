#!/bin/zsh
# Builds build/HoverRead.app: the app, the bundled ptts runtime, Info.plist, signed.
# Signs with the first "Apple Development" identity if available (so the Accessibility
# permission survives rebuilds), otherwise ad hoc.
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"

[[ -x vendor/ptts ]] || scripts/fetch-ptts.sh

swift build -c release --product HoverRead

APP=build/HoverRead.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/HoverRead "$APP/Contents/MacOS/"
cp vendor/ptts "$APP/Contents/MacOS/ptts"
cp Resources/Info.plist "$APP/Contents/"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/editor "$APP/Contents/Resources/editor" # CodeMirror for Practice (built from Tools/editor)

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
sign() {
  codesign --force --options runtime --sign "$IDENTITY" "$@" 2>/dev/null || {
    echo "Signing with '$IDENTITY' failed (Keychain locked?). Signing ad hoc instead."
    IDENTITY=-
    codesign --force --sign - "$@"
  }
}
sign --identifier com.hoverread.ptts "$APP/Contents/MacOS/ptts"
sign --identifier com.hoverread.app "$APP"

# Development convenience: use the model downloaded into ./models if none is installed.
MODEL_DST="$HOME/Library/Application Support/HoverRead/models/phonon-40m-multilingual"
if [[ ! -e "$MODEL_DST" && -f models/phonon-40m-multilingual/config.json ]]; then
  mkdir -p "${MODEL_DST:h}"
  ln -s "$ROOT/models/phonon-40m-multilingual" "$MODEL_DST"
  echo "Linked model: $MODEL_DST → models/phonon-40m-multilingual"
fi

VOICES_DST="$HOME/Library/Application Support/HoverRead/voices"
if [[ ! -e "$VOICES_DST" && -f models/phonon-voices/voices.jsonl ]]; then
  mkdir -p "${VOICES_DST:h}"
  ln -s "$ROOT/models/phonon-voices" "$VOICES_DST"
  echo "Linked voices: $VOICES_DST → models/phonon-voices"
fi

echo "Built $APP (signed: ${IDENTITY:0:17}…)"
