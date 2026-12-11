#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Resume Keystat
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ▶️
# @raycast.packageName Keystat

# Documentation:
# @raycast.description Start measuring typing again after a pause.

. "$(dirname "$0")/find-keystat.sh"
exec "$KEYSTAT" resume
