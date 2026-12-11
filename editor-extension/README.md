# Keystat for editors

A companion to the Keystat Mac app, for VS Code, Cursor and other editors built on VS Code.
Keystat measures your typing from key presses, so it cannot see which file you are in or what the
editor thinks of your code. This extension tells it: per language and per minute, how many keys
you typed in code files, how many characters arrived without being typed, and how many errors
appeared and cleared while you were typing. It also tells Keystat, live, whether your typing is
landing in a code file, so Keystat can file it as coding and file what you type into the chat box
or the terminal as prompting.

## What it records

One line per language per minute, containing only numbers and two short labels:

```json
{"v":1,"w":"<random id for this window>","seq":0,"ts":1796796960000,"editor":"cursor","lang":"python",
 "typed":9,"deleted":1,"other":40,"undo":1,"composed":0,"errUp":1,"errDown":1,"warnUp":0,"warnDown":0}
```

It never records code, text, file names, paths, workspace names or error messages. It has no
network code and no dependencies. Run **Keystat: Show What This Extension Records** from the
command palette to see this inside the editor, along with where the lines are written.

Lines are appended to `~/Library/Application Support/Keystat/spool/`, which the Keystat app reads.
If Keystat is not installed, the extension writes nothing.

## The live file

While an editor window is open the extension also keeps one small file in the same folder,
`<random id for this window>.live`, readable only by you:

```json
{"v":1,"w":"<random id for this window>","editor":"cursor","ts":1796800000000,"focused":true,
 "lang":"python","lastTyped":1796799999200}
```

- **ts**: when the file was written.
- **focused**: whether this editor window is in front.
- **lang**: the language of the file in front, or `null` when what is in front is not a document
  on disk (or on a remote host).
- **lastTyped**: when you last typed, deleted or composed a character in that file; `0` if you
  have not. Typing in the chat box, the terminal or a search field does not move it, which is how
  Keystat tells the two apart.

It is replaced whole (written to a temporary file, then renamed) when the window gains or loses
focus, when you switch files, at most once a second while you type, and every 5 seconds while the
window is in front. It is deleted when the window closes; if the editor is killed instead, the
file stays, Keystat ignores it after 12 seconds and removes it after a day. Like the records, it
holds no code, text, file names or paths.

## What the numbers mean, and their limits

- **typed**: edits with the shape one key press makes: a single character, an auto-closed pair,
  Enter with its indent, a closing bracket typed over the inserted one. Several cursors typing the
  same key count once.
- **other**: characters from anything else. The editor does not tell extensions whether an edit was
  a paste, a completion, a snippet, a formatter or an AI agent, so this is never labelled as AI.
  A completion of a single character looks like typing and is counted as typed.
- **errUp / errDown**: how many errors appeared and cleared in a file you were typing in, compared
  between pauses of about 1.5 seconds. These are net changes: fixing one error while making
  another reads as nothing. Errors that change in files you were not typing in are ignored.
- Only documents on disk (or on a remote host) count. Chat boxes, the commit message box, output
  panes and the terminal are not counted.
- Edits made while the editor window is not in front, or in a file you are not looking at, are
  ignored. Agent edits to files that are not open never reach an extension at all.

The typing rules were checked against real edit events in VS Code 1.103 and Cursor (API 1.128).
What Cursor Tab completions, agent edits and input-method composition look like has not been
captured yet.

## Install from this folder

```sh
npm install
npm run package            # writes keystat-editor-0.1.0.vsix
code --install-extension keystat-editor-0.1.0.vsix
```

For Cursor, use Cursor's own command-line tool, or "Extensions: Install from VSIX…" in the
command palette. The extension is not published to any marketplace yet.

Then `keystat editor` shows what it has reported.

## Develop

```sh
npm test                   # unit tests
scripts/host-test.sh       # runs inside a real editor, with a throwaway profile and scratch spool
```

`host-test.sh` takes the editor's binary as its argument (default VS Code; for Cursor,
`/Applications/Cursor.app/Contents/MacOS/Cursor`). It prints the records and, under `live`, the
live file after typing in a Python file, in an untitled document and in a JSON file, and exits 0
only if the run inside the editor passed.

Set `KEYSTAT_SPOOL` to redirect the output folder.

## Acknowledgements

The filter for telling typed edits from inserted ones follows the approach of
[typing-speed-vscode](https://github.com/willtheorangeguy/typing-speed-vscode) (MIT). The
counts-only record follows [Code::Stats](https://codestats.net). The allowlist of document types
follows [vscode-wakatime](https://github.com/wakatime/vscode-wakatime) (BSD-3-Clause). No code was
copied from any of them.

MIT licence.
