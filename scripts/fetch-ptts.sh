#!/bin/zsh
# Downloads the Phonon `ptts` runtime (MIT OR Apache-2.0) into vendor/ and verifies it
# against a pinned SHA-256. The model weights are separate; see README.
set -euo pipefail
ROOT="${0:A:h:h}"
VERSION=0.9.0
ARCHIVE="ptts-${VERSION}-aarch64-apple-darwin.tar.gz"
SHA256=18acf6351ddee4c8aa91459a2844319276b2c619c1cd35cbd647920f0d34b01a
URL="https://github.com/gradium-ai/xn-ptts/releases/download/v${VERSION}/${ARCHIVE}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL -o "$TMP/$ARCHIVE" "$URL"
echo "$SHA256  $TMP/$ARCHIVE" | shasum -a 256 -c - >/dev/null || { echo "Checksum mismatch for $ARCHIVE" >&2; exit 1; }
mkdir -p "$TMP/x" "$ROOT/vendor"
tar -xzf "$TMP/$ARCHIVE" -C "$TMP/x"
DIR="$TMP/x/ptts-${VERSION}-aarch64-apple-darwin"
cp "$DIR/ptts" "$ROOT/vendor/ptts"
cp "$DIR/LICENSE-MIT" "$DIR/LICENSE-APACHE" "$ROOT/vendor/"
chmod +x "$ROOT/vendor/ptts"
xattr -c "$ROOT/vendor/ptts" 2>/dev/null || true
echo "ptts $VERSION → vendor/ptts (checksum OK)"
