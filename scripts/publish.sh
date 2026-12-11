#!/bin/sh
# Publishes the current commit's files to the public repository as one new commit there.
#
#   scripts/publish.sh [message]
#
# The public repository has its own history: none of this repository's commits, and so none of
# their author addresses, go with it. The PRD, the work orders and the research report stay
# behind. The commit is authored with GitHub's no-reply address.
#
# Environment:
#   KEYSTAT_PUBLIC_REPO   owner/name on GitHub (default prnvyellayi/keystat)
#   KEYSTAT_PUBLIC_DIR    where the public clone is kept (default ../keystat-public)
set -eu
cd "$(dirname "$0")/.."

REPO="${KEYSTAT_PUBLIC_REPO:-prnvyellayi/keystat}"
DIR="${KEYSTAT_PUBLIC_DIR:-../keystat-public}"
MESSAGE="${1:-Update from $(git rev-parse --short HEAD)}"
NAME="prnvyellayi"
EMAIL="78556950+prnvyellayi@users.noreply.github.com"

fail() { echo "publish: $1" >&2; exit 1; }

# A git that is first on the PATH but cannot run (wrong processor type) must not pass for a clean tree.
git --version >/dev/null 2>&1 || PATH="/usr/bin:$PATH"
git --version >/dev/null 2>&1 || fail "no working git on the PATH."
CHANGES="$(git status --porcelain --untracked-files=no)" || fail "git status failed."
[ -z "$CHANGES" ] || fail "commit your changes first; only committed files are published."

if [ ! -d "$DIR/.git" ]; then
    mkdir -p "$DIR"
    git -C "$DIR" init -q -b main
    git -C "$DIR" remote add origin "https://github.com/$REPO.git"
fi

# Replace the public tree with this commit's files, minus what stays private.
git -C "$DIR" rm -r -q --cached . >/dev/null 2>&1 || true
find "$DIR" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git archive HEAD | tar -x -C "$DIR"
rm -rf "$DIR/docs/PRD.pdf" "$DIR/tasks" "$DIR/reports"

# Last look before anything leaves this Mac: no private address or key material in the tree.
if grep -rnIE "@gmail\.com|@flamapp\.com|BEGIN [A-Z ]*PRIVATE KEY|mongodb(\+srv)?://[^ .\"']*:[^ @\"']*@" "$DIR" --exclude-dir=.git; then
    fail "the lines above look private. Nothing was pushed."
fi

git -C "$DIR" add -A
if git -C "$DIR" diff --cached --quiet; then
    echo "publish: nothing new to publish."
    exit 0
fi
git -C "$DIR" -c user.name="$NAME" -c user.email="$EMAIL" commit -q -m "$MESSAGE"
git -C "$DIR" push -u origin main
echo "Published to https://github.com/$REPO"
