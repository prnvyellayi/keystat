#!/bin/sh
# One line for a status bar from `keystat today --json`: "51 wpm · 97% · 23m".
# Prints nothing, and exits 0, when Keystat has no data or is not installed, so the bar stays clean.
# Needs jq. Set KEYSTAT_BIN to use a particular keystat binary.
KEYSTAT="${KEYSTAT_BIN:-keystat}"
command -v "$KEYSTAT" >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0
"$KEYSTAT" today --json 2>/dev/null | jq -r '
    if (.chars // 0) == 0 then empty else
      "\(if .sentences.net_wpm then (.sentences.net_wpm | round | tostring) + " wpm · " else "" end)"
      + "\(if .accuracy then (.accuracy * 100 | round | tostring) + "% · " else "" end)"
      + "\((.active_seconds // 0) / 60 | round)m"
    end' 2>/dev/null
exit 0
