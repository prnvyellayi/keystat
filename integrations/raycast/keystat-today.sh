#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Keystat today
# @raycast.mode fullOutput

# Optional parameters:
# @raycast.icon ⌨️
# @raycast.packageName Keystat

# Documentation:
# @raycast.description Today's typing: speed, accuracy, active time and the split by mode.

. "$(dirname "$0")/find-keystat.sh"
exec "$KEYSTAT" today
