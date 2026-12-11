# Keystat

macOS menu-bar typing-stats app. README.md has the layout, status and open design questions.
The PRD is the spec: docs/PRD.pdf (19-page revision of 8 Dec 2026). It, `tasks/` and `reports/`
are kept out of the public repository; `scripts/publish.sh` leaves them behind.

If your prompt starts with `ROLE: EXECUTOR`, you are an executor: do the work order yourself and
never spawn subagents; if it is ambiguous or blocked, report back. Otherwise you coordinate:
see docs/delegation.md before delegating.

## Privacy constraints (hard rules: the product's promise depends on them)
- Typed text never reaches disk, logs, `print`/`NSLog`, or any stored or returned type. Only two
  places see characters: `TypingEngine` in the app, and the change handler in
  `editor-extension/src/extension.ts`, which reads inserted text for its length and shape and drops
  it. Everything either hands out is counts, timings and, from the extension, language names.
  Two text fields of the app's own are apart from this: the practice drill box, and the handle box
  in the Boards section, whose text is the public handle the person chose to send.
- Network code lives only in the `keystat-sync` target (opt-in leaderboards). The agent, the CLI,
  the UI and the libraries they link stay free of it: no URLSession, no sockets. They reach the
  leaderboard service only by starting `keystat-sync` as a child process. `NetworkBoundaryTests`
  greps the other targets. The capture process must stay offline.
- The widget extension is sandboxed and reads one file, `widget.json`, which only the agent
  writes (`WidgetSnapshot`: counts, timings, mode and key names). Never give it the database.
- Never develop against the real database or spool. Set `KEYSTAT_DB` and `KEYSTAT_SPOOL` to
  scratch paths; `make demo` and `editor-extension/scripts/host-test.sh` do.
- Everything in the spool folder comes from outside the app. Treat it as untrusted: record lines
  go through `EditorRecord.parse`, live files (`<writer>.live`) through `EditorHintReader` and
  `EditorHint.parse`, and nowhere else.
- Do not trigger the Input Monitoring prompt or call `CGRequestListenEventAccess` outside the
  consent flow.

## Build and verify
- `make test`, not `swift test`: XCTest needs Xcode, and xcode-select points at the Command Line
  Tools here. It builds into `.build-test`, separate from `swift build`'s `.build`, because the
  two compilers cannot share build products. Check its exit code before committing. One test: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter <Class>/<test>`.
- Toolchain is Swift 5.9: no Swift 6 features.
- UI changes: `make demo`, then look at the PNGs in build/demo/screens. Live capture cannot be
  tested without a person granting the permission; say so when a change depends on it.
- `make app` signs with the local identity from `scripts/dev-signing.sh` if it exists, which keeps
  the Input Monitoring grant across rebuilds. Without it builds are ad-hoc signed and every
  rebuild drops the grant.

## Editor extension
- `editor-extension/` is a zero-dependency VS Code extension (TypeScript). `npm test` for unit
  tests; `scripts/host-test.sh [editor binary]` runs it inside a real editor with a throwaway
  profile. It must use stable APIs only and keep `engines.vscode` old: Cursor lags upstream.
- `reference/` holds clones of other projects for study. It is git-ignored; never run their code,
  and do not copy from `aw-watcher-vscode` (MPL-2.0).

## Gotchas
- Virtual key codes are not ASCII (97 is F6, 116 is Page Up). In tests use key code 0 for
  printable keys; the engine tells them apart by character.
- The settings type is `UserSettings`: `Settings` clashes with SwiftUI. Top-level CLI functions
  named `pause` or `resume` clash with POSIX.
- `SpellWordChecker` checks the user's own languages on purpose. The checker's automatic mode,
  and checking every regional variant, both accept "teh".
- `TypingEngine`, `CaptureController` and `DashboardModel` are main-thread only.
