# Sourced by the Keystat script commands: sets KEYSTAT to the keystat command, or stops with a
# message. Raycast runs scripts with a short PATH, so the usual install places are tried too.
# Set KEYSTAT_BIN to use a particular binary.
KEYSTAT=""
for candidate in "${KEYSTAT_BIN:-}" "$(command -v keystat 2>/dev/null)" /opt/homebrew/bin/keystat /usr/local/bin/keystat \
    "$HOME/.local/bin/keystat" /Applications/Keystat.app/Contents/MacOS/keystat "$HOME/Applications/Keystat.app/Contents/MacOS/keystat"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        KEYSTAT="$candidate"
        break
    fi
done
if [ -z "$KEYSTAT" ]; then
    echo "keystat not found. Install Keystat, or set KEYSTAT_BIN."
    exit 1
fi
