#!/bin/zsh
# Builds SelectionProbe.app in ./build and signs it.
# Uses the first "Apple Development" identity if present, so the Accessibility
# permission survives rebuilds; otherwise signs ad hoc (permission must be re-granted after each build).
set -euo pipefail
cd "${0:A:h}"

swift build -c release

APP=build/SelectionProbe.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/SelectionProbe "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
if ! codesign --force --options runtime --identifier com.hoverread.selectionprobe --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "Signing with '$IDENTITY' failed (Keychain locked?). Signing ad hoc instead."
  IDENTITY=-
  codesign --force --identifier com.hoverread.selectionprobe --sign - "$APP"
fi
echo "Built $APP (signed: ${IDENTITY:0:17}…)"
