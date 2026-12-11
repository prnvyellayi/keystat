#!/bin/sh
# Installs Keystat on a Mac that has nothing but this script:
#
#   curl -fsSL https://raw.githubusercontent.com/prnvyellayi/keystat/main/scripts/get-keystat.sh | sh
#
# It downloads the released app and its checksum, checks one against the other, checks the app's
# code signature, copies the app to /Applications, and runs `keystat setup`. Setup asks you to
# agree to the privacy rules and opens System Settings so you can switch on Input Monitoring:
# macOS lets no installer do that part for you.
#
# Environment, mostly for testing:
#   KEYSTAT_RELEASE_BASE   where Keystat.zip and Keystat.zip.sha256 live (https:// or file://)
#   KEYSTAT_INSTALL_DIR    where to put Keystat.app (default /Applications, else ~/Applications)
#   KEYSTAT_NO_SETUP=1     install only; do not run setup
set -eu

# The newest release on GitHub.
RELEASE_BASE="${KEYSTAT_RELEASE_BASE:-https://github.com/prnvyellayi/keystat/releases/latest/download}"

fail() { echo "keystat install: $1" >&2; exit 1; }

case "$RELEASE_BASE" in
    https://*|file://*) ;;
    *) fail "refusing to download from $RELEASE_BASE: only https:// (or file:// for testing) is allowed." ;;
esac

[ "$(uname -s)" = "Darwin" ] || fail "Keystat is a macOS app."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 14 ] || fail "Keystat needs macOS 14 or later; this Mac has $(sw_vers -productVersion)."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading Keystat …"
curl -fsSL "$RELEASE_BASE/Keystat.zip" -o "$WORK/Keystat.zip" || fail "could not download $RELEASE_BASE/Keystat.zip"
curl -fsSL "$RELEASE_BASE/Keystat.zip.sha256" -o "$WORK/Keystat.zip.sha256" || fail "could not download the checksum for Keystat.zip"

EXPECTED="$(awk '{print $1; exit}' "$WORK/Keystat.zip.sha256")"
ACTUAL="$(shasum -a 256 "$WORK/Keystat.zip" | awk '{print $1}')"
[ -n "$EXPECTED" ] && [ "$ACTUAL" = "$EXPECTED" ] || fail "the download does not match its checksum. Nothing was installed.
  expected ${EXPECTED:-<empty>}
  actual   $ACTUAL"

ditto -x -k "$WORK/Keystat.zip" "$WORK/unpacked"
SOURCE="$WORK/unpacked/Keystat.app"
[ -d "$SOURCE" ] || fail "the download does not contain Keystat.app. Nothing was installed."
codesign --verify --strict "$SOURCE" 2>/dev/null || fail "the app's code signature does not verify. Nothing was installed."

# The app must be able to run on this Mac's processor.
ARCHS="$(lipo -archs "$SOURCE/Contents/MacOS/KeystatAgent" 2>/dev/null || true)"
case " $ARCHS " in
    *" $(uname -m) "*) ;;
    *) fail "this build runs on [$ARCHS] and this Mac is $(uname -m). Nothing was installed." ;;
esac

DIR="${KEYSTAT_INSTALL_DIR:-}"
if [ -z "$DIR" ]; then
    if [ -w /Applications ]; then DIR="/Applications"; else DIR="$HOME/Applications"; fi
fi
mkdir -p "$DIR"
DEST="$DIR/Keystat.app"

# Quit a running copy so its files can be replaced; it saves its counts on the way out.
if pgrep -f "Keystat.app/Contents/MacOS/KeystatAgent" >/dev/null 2>&1; then
    osascript -e 'tell application id "app.keystat.Keystat" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "Keystat.app/Contents/MacOS/KeystatAgent" >/dev/null 2>&1 || break
        sleep 0.5
    done
fi

rm -rf "$DEST"
ditto "$SOURCE" "$DEST"
echo "Installed $DEST"

if [ "${KEYSTAT_NO_SETUP:-}" = 1 ]; then exit 0; fi

# This script usually arrives through a pipe, so setup's questions must read from the terminal.
if [ -r /dev/tty ]; then
    exec "$DEST/Contents/MacOS/keystat" setup </dev/tty
else
    echo "No terminal to ask questions on. Finish with: $DEST/Contents/MacOS/keystat setup"
fi
