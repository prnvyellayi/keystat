#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Pause Keystat for 1 hour
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ⏸️
# @raycast.packageName Keystat

# Documentation:
# @raycast.description Stop measuring typing for one hour. Capture resumes by itself.

. "$(dirname "$0")/find-keystat.sh"
exec "$KEYSTAT" pause 1h
