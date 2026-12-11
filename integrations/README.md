# Keystat integrations

Everything here reads Keystat through its command-line tool. Nothing talks to the network, and
nothing here sees keys: the tool only reads the counts and timings in Keystat's database.

## Status lines

`statusline.sh` prints one line from `keystat today --json`, for example `51 wpm · 97% · 23m`
(speed in sentences, accuracy, active typing today). It prints nothing when there is no typing
today, no database, or no `keystat` or `jq` on the PATH, so a status bar stays clean. It needs
[jq](https://jqlang.github.io/jq/); recent versions of macOS ship it as `/usr/bin/jq`.

Copy it somewhere on your PATH, or use its full path below.

### tmux

In `~/.tmux.conf`:

```tmux
set -g status-interval 60
set -g status-right "#(/path/to/keystat/integrations/statusline.sh) | %H:%M"
```

### Starship

In `~/.config/starship.toml`:

```toml
[custom.keystat]
command = "/path/to/keystat/integrations/statusline.sh"
when = "command -v keystat"
symbol = "⌨ "
format = "[$symbol$output]($style) "
style = "dimmed"
```

Starship runs custom modules on every prompt, so each prompt runs `keystat today --json` once.

### Without the script

The same in one line, if you would rather not keep a file:

```sh
keystat today --json | jq -r '"\(.sentences.net_wpm // 0 | round) wpm \(.accuracy // 0 | . * 100 | round)%"'
```

Other fields of `keystat today --json` you can show: `active_seconds`, `session_seconds`,
`code.lines_per_minute`, `goal.progress` and `goal.target` (when a goal is set), and `modes`.

## Raycast

`raycast/` holds three [Script Commands](https://github.com/raycast/script-commands): "Keystat
today", "Pause Keystat for 1 hour" and "Resume Keystat". In Raycast, open Settings → Extensions →
Script Commands → Add Directories and choose the `raycast` folder. Keep `find-keystat.sh` beside
the three scripts: they use it to find the `keystat` command, since Raycast runs scripts with a
short PATH.

## ActivityWatch

```sh
keystat export activitywatch --days 30 --out keystat-activitywatch.json
```

writes a file in ActivityWatch's bucket export format: one bucket, `keystat-typing`, with one event
per hour and mode (the event starts at the top of the hour and lasts that hour's active typing
seconds; its data holds `mode`, `net_wpm`, `chars` and `accuracy`). The bucket's `hostname` is
`unknown`: the format requires the field, and the Mac's name is not written. ActivityWatch can take
the file in through its import endpoint; Keystat does not send it:

```sh
curl -X POST -H 'Content-Type: application/json' --data-binary @keystat-activitywatch.json http://localhost:5600/api/0/import
```

Importing the same file twice adds nothing: ActivityWatch skips events it already has. An hour
that grew since the last export is a different event, so re-export whole days rather than today.

## What was checked, and what was not

- `statusline.sh` and the one-line `jq` command: run against a scratch database with simulated
  typing, an empty database, a missing database and a missing binary.
- The three Raycast scripts: run from a shell against a scratch database. Their metadata comments
  follow Raycast's documented fields. **Not checked:** they have not been loaded into Raycast.
- **Not checked:** the tmux lines inside tmux, and the Starship module inside Starship (Starship
  was not installed where this was written). Only the command they run was run.
- The ActivityWatch file: its shape was checked against the bucket and event types and the import
  endpoint in `aw-server-rust`'s source. **Not checked:** it has not been imported into a running
  ActivityWatch.

## Not built

- **Apple Shortcuts actions.** They need App Intents, and App Intents need the metadata step that
  Xcode runs when it builds an app. Keystat is built with Swift Package Manager alone, which has
  no such step, so an intent compiled here would never appear in Shortcuts. Until then, Shortcuts'
  "Run Shell Script" action can call `keystat today --json`.
- A Raycast extension with its own views (a Node.js project in Raycast's store). The script
  commands above cover the same three actions.
