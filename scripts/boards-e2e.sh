#!/bin/bash
# End-to-end check of the leaderboards, all on this Mac: the Python service on a free localhost
# port with a scratch database, two scratch Keystat databases filled by `keystat-dev simulate`,
# and the real `keystat board` commands (which start `keystat-sync`) driving it.
#
# It never touches the real Keystat data: every command gets KEYSTAT_DB and KEYSTAT_SPOOL pointed
# into a temporary folder, which is removed at the end. Exit status 0 means every check passed.
set -euo pipefail
cd "$(dirname "$0")/.."

BIN=.build/debug
WORK="$(mktemp -d "${TMPDIR:-/tmp}/keystat-boards-e2e.XXXXXX")"
SERVER_PID=""
CHECKS=0

cleanup() {
    if [ -n "$SERVER_PID" ]; then
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
    echo "FAILED: $*" >&2
    if [ -f "$WORK/server.log" ]; then echo "--- server log (last lines)" >&2; tail -5 "$WORK/server.log" >&2; fi
    exit 1
}
pass() { CHECKS=$((CHECKS + 1)); echo "  ok: $*"; }
step() { echo; echo "== $*"; }

# keystat for person a or b, against that person's scratch data only.
ks() {
    local who="$1"; shift
    # KEYSTAT_BOARDS_SERVER set to nothing: no default server, so nothing here can reach the real one.
    KEYSTAT_BOARDS_SERVER="" KEYSTAT_DB="$WORK/$who/keystat.sqlite" KEYSTAT_SPOOL="$WORK/$who/spool" "$BIN/keystat" "$@"
}

# Runs a command, prints what it printed, and checks its exit status and a phrase in its output.
#   expect <status> <phrase> <command...>
expect() {
    local want="$1" phrase="$2"; shift 2
    local status=0
    OUT="$("$@" 2>&1)" || status=$?
    printf '%s\n' "$OUT" | cut -c1-200 | sed 's/^/    | /'
    [ "$status" -eq "$want" ] || fail "exit status $status, wanted $want: $*"
    printf '%s' "$OUT" | grep -qF -- "$phrase" || fail "output lacks \"$phrase\": $*"
    pass "$* -> exit $status, says \"$phrase\""
}

# A signed request made by hand, for the cases the client would never send.
#   raw <credentials file> <METHOD> <path> [body] [bad-signature|stale]   prints: <status> <body>
cat > "$WORK/raw.py" <<'PY'
import hashlib, hmac, http.client, json, sys, time
from urllib.parse import urlsplit
credentials = json.load(open(sys.argv[1]))
method, path = sys.argv[2], sys.argv[3]
body = sys.argv[4].encode() if len(sys.argv) > 4 else b""
fault = sys.argv[5] if len(sys.argv) > 5 else ""
timestamp = str(int(time.time()) - (600 if fault == "stale" else 0))
message = b"\n".join([method.encode(), path.encode(), timestamp.encode(), body])
signature = hmac.new(credentials["secret"].encode(), message, hashlib.sha256).hexdigest()
if fault == "bad-signature":
    signature = signature[::-1]
server = urlsplit(credentials["server"])
connection = http.client.HTTPConnection(server.hostname, server.port, timeout=10)
connection.request(method, path, body=body, headers={
    "X-Keystat-Install": credentials["install_id"], "X-Keystat-Timestamp": timestamp, "X-Keystat-Signature": signature,
})
response = connection.getresponse()
print(response.status, response.read().decode())
PY
raw() { python3 "$WORK/raw.py" "$@"; }

# Checks a hand-made request's status and a phrase in the answer.
#   expect_raw <status> <phrase> <raw arguments...>
expect_raw() {
    local want="$1" phrase="$2"; shift 2
    OUT="$(raw "$@")"
    printf '%s\n' "$OUT" | cut -c1-400 | sed 's/^/    | /'
    [ "${OUT%% *}" = "$want" ] || fail "status ${OUT%% *}, wanted $want: $2 $3"
    printf '%s' "$OUT" | grep -qF -- "$phrase" || fail "answer lacks \"$phrase\": $2 $3"
    pass "$2 $3 ${5:-} -> $want, says \"$phrase\""
}

# One number out of the server's own database.
server_count() { python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2], sys.argv[3:]).fetchone()[0])' "$WORK/boards.sqlite" "$@"; }

step "Build"
swift build > "$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log" >&2; fail "swift build"; }
for tool in keystat keystat-sync keystat-dev; do [ -x "$BIN/$tool" ] || fail "$BIN/$tool is missing"; done
pass "swift build"

step "Two scratch Keystat databases"
mkdir -p "$WORK/a" "$WORK/b"
"$BIN/keystat-dev" simulate "$WORK/a/keystat.sqlite" 14 > /dev/null
"$BIN/keystat-dev" simulate "$WORK/b/keystat.sqlite" 6 > /dev/null
ks a goal minutes 30 > /dev/null
ks b goal minutes 300 > /dev/null
pass "simulated 14 days for a and 6 for b; a's goal is 30 minutes a day, b's an unreachable 300"

step "Start the service on a free localhost port"
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 server/keystat_boards.py --db "$WORK/boards.sqlite" --port "$PORT" > "$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
    python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 0.2)' "$PORT" 2>/dev/null && break
    kill -0 "$SERVER_PID" 2>/dev/null || fail "the service stopped at once"
    sleep 0.1
done
SERVER="http://127.0.0.1:$PORT"
pass "service listening on $SERVER"

step "Nothing is sent before a handle is registered"
expect 0 "PUT /v1/days/" ks a board preview
expect 1 "No leaderboard server is set" ks a board push
expect 1 "must be https" ks a board server "http://example.org"
expect 0 "Nothing has been sent" ks a board server "$SERVER"
expect 1 "No handle registered" ks a board push
expect 1 "No handle registered" ks a board
REQUESTS="$(grep -c '" [0-9][0-9][0-9] ' "$WORK/server.log" || true)"
[ "$REQUESTS" = "0" ] || fail "the service saw $REQUESTS request(s) before anyone registered"
pass "the service saw no request at all up to here"

step "Register two handles"
expect 0 "Registered as e2e_ada" ks a board register e2e_ada
expect 0 "Nothing has been sent" ks b board server "$SERVER"
expect 1 "that handle is taken" ks b board register E2E_Ada
expect 1 "A handle is 3 to 24" ks b board register "bob@example.org"
expect 0 "Registered as e2e_bob" ks b board register e2e_bob
MODE="$(stat -f %Lp "$WORK/a/boards.json")"
[ "$MODE" = "600" ] || fail "boards.json has mode $MODE, wanted 600"
pass "boards.json is mode 600"
python3 - "$WORK/a/keystat.sqlite" "$WORK/a/boards.json" <<'PY' || fail "the secret is in the Keystat database"
import json, sys
secret = json.load(open(sys.argv[2]))["secret"].encode()
sys.exit(1 if secret in open(sys.argv[1], "rb").read() else 0)
PY
pass "the secret is not in the Keystat database"

step "Days are refused until the person is on a board"
expect 1 "you are not on a board" ks a board push
[ "$(server_count 'SELECT COUNT(*) FROM days')" = "0" ] || fail "the service stored days for someone on no board"
pass "the service holds no days"

step "Create a board, and a non-member cannot read it"
expect 0 "Its code is" ks a board create E2E team
CODE="$(printf '%s' "$OUT" | sed -n 's/.*Its code is \([a-z0-9]*\).*/\1/p' | head -1)"
[ "${#CODE}" = "8" ] || fail "board code \"$CODE\" is not 8 characters"
pass "board code $CODE has 8 characters"
expect_raw 403 "only members may read a board" "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=speed"
expect 0 "Joined E2E team" ks b board join "$CODE"
expect 0 "Joined Global" ks a board join global

step "Push"
expect 0 "sent" ks a board push
[ "$(printf '%s\n' "$OUT" | grep -c ' sent$')" -ge 13 ] || fail "a pushed fewer than 13 days"
pass "a pushed $(printf '%s\n' "$OUT" | grep -c ' sent$') days"
expect 0 "sent" ks b board push
SENT="$(ks a board preview | grep -c '^PUT ')"
[ "$(server_count 'SELECT COUNT(*) FROM days d JOIN installs i ON i.id = d.install WHERE i.handle = ?' e2e_ada)" = "$SENT" ] \
    || fail "the service holds a different number of days for a than preview lists"
pass "the service holds exactly the $SENT days preview lists for a"

step "Ranks for both"
expect 0 "E2E team ($CODE)" ks a board
printf '%s' "$OUT" | grep -qF "Global (global)" || fail "a's ranks lack the global board"
pass "a sees both boards"
expect 0 "E2E team ($CODE)" ks b board
[ "$(stat -f %Lp "$WORK/b/boards-cache.json")" = "600" ] || fail "boards-cache.json is not mode 600"
pass "boards-cache.json written, mode 600"
expect_raw 200 '"notice":"Boards are for fun, not prizes."' "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=speed"
python3 - "$OUT" <<'PY' || fail "the all-time ranking is not what was expected"
import json, sys
view = json.loads(sys.argv[1].split(" ", 1)[1])
rows = view["rows"]
assert sorted(r["handle"] for r in rows) == ["e2e_ada", "e2e_bob"], rows
assert all(set(r) == {"rank", "handle", "value", "active_minutes"} for r in rows), rows
assert [r["rank"] for r in rows][0] == 1 and rows[0]["value"] >= rows[1]["value"], rows
assert all(r["active_minutes"] >= 120 for r in rows), rows
assert view["you"]["handle"] == "e2e_bob" and view["you"]["ranked"] is True, view["you"]
PY
pass "all-time speed ranks both handles, each row holding rank, handle, value and active minutes only"
expect_raw 200 '"metric":"consistency"' "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=consistency"
python3 - "$OUT" <<'PY' || fail "consistency does not reflect the two goals"
import json, sys
rows = {r["handle"]: r["value"] for r in json.loads(sys.argv[1].split(" ", 1)[1])["rows"]}
assert rows["e2e_ada"] >= 10 and rows["e2e_bob"] == 0, rows
PY
pass "consistency counts a's goal days and none for b's unreachable goal"

step "Requests the service must refuse"
expect_raw 401 "not signed by a known install" "$WORK/b/boards.json" GET "/v1/me" "" bad-signature
expect_raw 401 "more than 5 minutes off" "$WORK/b/boards.json" GET "/v1/me" "" stale
TODAY="$(date +%Y-%m-%d)"
TOO_FAST='{"goal_met":true,"modes":{"prose":{"accuracy":0.99,"active_minutes":60,"burst_count":50,"clean_words":900,"median_burst_wpm":120,"net_wpm":301,"rhythm":0.4}}}'
expect_raw 400 "net_wpm must be a number from 0 to 300" "$WORK/b/boards.json" PUT "/v1/days/$TODAY" "$TOO_FAST"
EXTRA='{"goal_met":true,"modes":{"prose":{"accuracy":0.99,"active_minutes":60,"burst_count":50,"clean_words":900,"median_burst_wpm":60,"net_wpm":60,"rhythm":0.4,"keys":{"a":12}}}}'
expect_raw 400 "must have exactly the keys" "$WORK/b/boards.json" PUT "/v1/days/$TODAY" "$EXTRA"
MACRO='{"goal_met":true,"modes":{"prose":{"accuracy":1,"active_minutes":400,"burst_count":50,"clean_words":9000,"median_burst_wpm":200,"net_wpm":200,"rhythm":0.01}}}'
expect_raw 200 '"ranked":false' "$WORK/b/boards.json" PUT "/v1/days/2020-01-01" "$MACRO"
expect_raw 200 '"handle":"e2e_bob"' "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=2020-W01&mode=all&metric=speed"
printf '%s' "$OUT" | grep -qF '"rows":[]' || fail "a macro's day was ranked"
pass "a day with near-identical key intervals is stored unranked and ranks nobody"
expect_raw 404 "no such endpoint" "$WORK/b/boards.json" GET "/v1/days/$TODAY"

step "Hide"
expect 0 "Your rank is hidden" ks a board hide on
expect_raw 200 '"handle":"e2e_bob"' "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=speed"
python3 - "$OUT" <<'PY' || fail "a hidden member is still listed"
import json, sys
assert [r["handle"] for r in json.loads(sys.argv[1].split(" ", 1)[1])["rows"]] == ["e2e_bob"]
PY
pass "b no longer sees a in the rows"
expect_raw 200 '"reason":"your rank is hidden"' "$WORK/a/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=speed"
python3 - "$OUT" <<'PY' || fail "a hidden member lost their own figure"
import json, sys
you = json.loads(sys.argv[1].split(" ", 1)[1])["you"]
assert you["hidden"] is True and you["ranked"] is False and you["value"] is not None and you["rank"] in (1, 2), you
PY
pass "a still sees their own figure, marked hidden"
expect 0 "Your rank is shown again" ks a board hide off

step "Leave"
expect 0 "Left global" ks a board leave global
printf '%s' "$OUT" | grep -qF "deleted every day" && fail "leaving one of two boards deleted a's days"
[ "$(server_count 'SELECT COUNT(*) FROM days d JOIN installs i ON i.id = d.install WHERE i.handle = ?' e2e_ada)" = "$SENT" ] || fail "a's days changed"
pass "a left one of two boards and kept their days"
expect 0 "the server deleted every day you sent" ks b board leave "$CODE"
[ "$(server_count 'SELECT COUNT(*) FROM days d JOIN installs i ON i.id = d.install WHERE i.handle = ?' e2e_bob)" = "0" ] || fail "b's days are still on the server"
[ "$(server_count 'SELECT COUNT(*) FROM day_modes m JOIN installs i ON i.id = m.install WHERE i.handle = ?' e2e_bob)" = "0" ] || fail "b's per-mode rows are still on the server"
pass "b left their last board and the service holds none of b's days"
expect_raw 403 "only members may read a board" "$WORK/b/boards.json" GET "/v1/boards/$CODE?week=all&mode=all&metric=speed"

step "Delete"
cp "$WORK/a/boards.json" "$WORK/a-old-credentials.json"
INSTALL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["install_id"])' "$WORK/a/boards.json")"
expect 0 "The server deleted your handle" ks a board delete-me --yes
for QUERY in "SELECT COUNT(*) FROM installs WHERE id = ?" "SELECT COUNT(*) FROM memberships WHERE install = ?" \
             "SELECT COUNT(*) FROM days WHERE install = ?" "SELECT COUNT(*) FROM day_modes WHERE install = ?"; do
    [ "$(server_count "$QUERY" "$INSTALL")" = "0" ] || fail "rows left after delete-me: $QUERY"
done
pass "the service holds no install, membership or day of a"
[ "$(server_count 'SELECT COUNT(*) FROM boards WHERE code = ?' "$CODE")" = "0" ] || fail "the empty board is still there"
pass "the board nobody is on was removed"
[ ! -e "$WORK/a/boards.json" ] && [ ! -e "$WORK/a/boards-cache.json" ] || fail "boards.json or the saved rankings are still on disk"
pass "boards.json and the saved rankings are gone from a's data folder"
expect_raw 401 "not signed by a known install" "$WORK/a-old-credentials.json" GET "/v1/me"
expect 1 "No leaderboard server is set" ks a board push

echo
echo "ALL $CHECKS CHECKS PASSED"
