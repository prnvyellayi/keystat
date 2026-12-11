#!/bin/sh
# Runs the extension inside a real editor, in a throwaway profile with a scratch spool.
# Usage: scripts/host-test.sh [path to the editor's binary]
# Prints what the editor emitted (change shapes as lengths only) and what the extension wrote:
# the spool records, and under "live" the live-state file at three moments.
# Exits 0 only if the run inside the editor reported ok.
set -eu
cd "$(dirname "$0")/.."
BIN="${1:-/Applications/Visual Studio Code.app/Contents/MacOS/Electron}"
WORK="$(mktemp -d)"
mkdir -p "$WORK/ws"
npm run build >/dev/null 2>&1
npm run build:tests >/dev/null 2>&1
unset ELECTRON_RUN_AS_NODE
KEYSTAT_TEST_ASSUME_FOCUSED=1 KEYSTAT_SPOOL="$WORK/spool" KEYSTAT_TEST_OUT="$WORK/result.json" KEYSTAT_TEST_WORKDIR="$WORK/ws" \
  "$BIN" --extensionDevelopmentPath="$PWD" --extensionTestsPath="$PWD/out/test/integration/suite.js" \
  --user-data-dir="$WORK/user" --extensions-dir="$WORK/ext" --disable-extensions \
  --disable-workspace-trust --skip-welcome --skip-release-notes "$WORK/ws" >"$WORK/host.log" 2>&1 &
HOST=$!
# Some editors do not close the test window on their own: wait for the result, then stop this instance only.
for _ in $(seq 1 60); do
  [ -f "$WORK/result.json" ] && break
  kill -0 "$HOST" 2>/dev/null || break
  sleep 1
done
sleep 1
kill "$HOST" 2>/dev/null || true
# Set KEYSTAT_KEEP_SPOOL to a folder to keep what the extension wrote, for feeding to `keystat editor`.
if [ -n "${KEYSTAT_KEEP_SPOOL:-}" ] && [ -d "$WORK/spool" ]; then mkdir -p "$KEYSTAT_KEEP_SPOOL" && cp "$WORK/spool"/* "$KEYSTAT_KEEP_SPOOL"/; fi
if [ ! -f "$WORK/result.json" ]; then echo "NO RESULT. Host log:"; tail -20 "$WORK/host.log"; exit 1; fi
cat "$WORK/result.json"
echo
# The window was closed or stopped above; a clean close removes the live file.
if ls "$WORK/spool"/*.live >/dev/null 2>&1; then echo "live file after the window closed: STILL THERE"; else echo "live file after the window closed: removed"; fi
STATUS=0
grep -q '"ok": true' "$WORK/result.json" || STATUS=1
rm -rf "$WORK"
exit $STATUS
