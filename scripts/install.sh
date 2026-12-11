#!/bin/sh
# Installs Keystat and runs its setup. One command; the only thing you do by hand is switch on
# Input Monitoring when System Settings opens, because macOS lets nobody do that for you.
#
#   scripts/install.sh                          build from this checkout and install
#   scripts/install.sh --from Keystat.zip --sha256 <sum>   install a released build after checking it
#
# Options:
#   --dir <folder>   where to put Keystat.app (default: /Applications, or ~/Applications if that is not writable)
#   --no-setup       copy the app only; do not run `keystat setup`
set -eu

FROM="" SUM="" DIR="" SETUP=1
while [ $# -gt 0 ]; do
    case "$1" in
        --from) FROM="$2"; shift 2 ;;
        --sha256) SUM="$2"; shift 2 ;;
        --dir) DIR="$2"; shift 2 ;;
        --no-setup) SETUP=0; shift ;;
        *) echo "install.sh: unknown option $1" >&2; exit 2 ;;
    esac
done

fail() { echo "install.sh: $1" >&2; exit 1; }
[ "$(uname -s)" = "Darwin" ] || fail "Keystat is a macOS app."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$FROM" ]; then
    [ -f "$FROM" ] || fail "no such file: $FROM"
    # A released build is only installed if it matches the checksum published with it.
    [ -n "$SUM" ] || fail "--from needs --sha256 <checksum> so the download can be verified."
    ACTUAL="$(shasum -a 256 "$FROM" | awk '{print $1}')"
    [ "$ACTUAL" = "$SUM" ] || fail "checksum mismatch for $FROM
  expected $SUM
  actual   $ACTUAL
Nothing was installed."
    ditto -x -k "$FROM" "$WORK"
    SOURCE="$WORK/Keystat.app"
    [ -d "$SOURCE" ] || fail "the archive does not contain Keystat.app"
else
    cd "$(dirname "$0")/.."
    ./scripts/bundle.sh
    SOURCE="build/Keystat.app"
fi
codesign --verify --strict "$SOURCE" || fail "the app's signature does not verify. Nothing was installed."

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

if [ "$SETUP" = 1 ]; then
    exec "$DEST/Contents/MacOS/keystat" setup
fi
