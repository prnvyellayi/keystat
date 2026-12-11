import * as crypto from "node:crypto";
import * as vscode from "vscode";
import { Aggregator, DiagnosticTracker } from "./aggregate";
import { classify, isEmpty } from "./classify";
import { LiveSchedule, liveState } from "./live";
import { LiveFile, Spool, spoolDirectory } from "./spool";

// Only real documents count. Chat inputs, the commit box, output panes and settings are text
// documents too, each with its own scheme, and new ones appear with editor updates: an allowlist
// keeps prompt typing out without having to know them all.
const ALLOWED_SCHEMES = new Set(["file", "vscode-remote"]);

/** Errors need this long after the last key press to settle; half-typed lines are not errors. */
const SETTLE_MS = 1500;
/** A slow language server may report later than that. Changes this long after typing still count as yours. */
const ATTRIBUTION_MS = 10_000;
const FLUSH_MS = 15_000;

function editorName(appName: string): string {
  const name = appName.toLowerCase();
  if (name.includes("cursor")) return "cursor";
  if (name.includes("windsurf")) return "windsurf";
  if (name.includes("vscodium")) return "vscodium";
  if (name.includes("visual studio code") || name.includes("code - ")) return "vscode";
  return "other";
}

function languageOf(document: vscode.TextDocument): string {
  return /^[A-Za-z0-9_.+#-]{1,40}$/.test(document.languageId) ? document.languageId : "other";
}

export interface KeystatExtensionApi {
  /** Writes everything counted so far, including the current minute. For tests. */
  flush(): void;
  readonly spoolDirectory: string;
  /** The file holding this window's live state. */
  readonly liveFile: string;
}

export function activate(context: vscode.ExtensionContext): KeystatExtensionApi | undefined {
  // Keystat is a Mac app; elsewhere there is nothing to report to.
  if (process.platform !== "darwin") return undefined;

  const writer = crypto.randomUUID();
  const directory = spoolDirectory();
  const spool = new Spool(directory, writer);
  const appLabel = editorName(vscode.env.appName);
  const aggregator = new Aggregator(writer, appLabel);
  const diagnostics = new DiagnosticTracker();
  const lastTyped = new Map<string, number>();
  const settleTimers = new Map<string, NodeJS.Timeout>();

  const counted = (document: vscode.TextDocument) => ALLOWED_SCHEMES.has(document.uri.scheme);
  // The in-editor test runs in a window that is rarely in front; it sets this to get past the focus check.
  const assumeFocused = process.env.KEYSTAT_TEST_ASSUME_FOCUSED === "1";

  /** Reads the document's error and warning counts. Messages and ranges are never looked at. */
  const sample = (document: vscode.TextDocument, attribute: boolean) => {
    let errors = 0;
    let warnings = 0;
    for (const diagnostic of vscode.languages.getDiagnostics(document.uri)) {
      if (diagnostic.severity === vscode.DiagnosticSeverity.Error) errors += 1;
      else if (diagnostic.severity === vscode.DiagnosticSeverity.Warning) warnings += 1;
    }
    const delta = diagnostics.sample(document.uri.toString(), errors, warnings, attribute);
    if (delta) aggregator.addDelta(languageOf(document), delta, Date.now());
  };

  const recentlyTyped = (uri: string, within: number) => {
    const at = lastTyped.get(uri);
    return at !== undefined && Date.now() - at <= within;
  };

  const flush = (everything: boolean) => {
    spool.write(aggregator.drain(Date.now(), everything));
  };

  const focused = () => vscode.window.state.focused || assumeFocused;
  const liveFile = new LiveFile(directory, writer);
  // What the app needs to tell code typing from the rest: which language is in front, and when
  // typing last landed in that document. Typing in the chat box or the terminal moves neither.
  const live = new LiveSchedule(() => {
    const document = vscode.window.activeTextEditor?.document;
    const active = document && counted(document) ? document : undefined;
    liveFile.write(liveState({
      writer,
      editor: appLabel,
      now: Date.now(),
      focused: focused(),
      lang: active ? languageOf(active) : null,
      lastTyped: active ? lastTyped.get(active.uri.toString()) : undefined,
    }));
  }, { now: Date.now, set: (callback, ms) => setTimeout(callback, ms), clear: (handle) => clearTimeout(handle as NodeJS.Timeout) });

  context.subscriptions.push(
    vscode.workspace.onDidChangeTextDocument((event) => {
      if (event.contentChanges.length === 0 || !counted(event.document)) return;
      // Only what the person is looking at: edits to background documents are not their typing.
      if (!focused()) return;
      if (vscode.window.activeTextEditor?.document !== event.document) return;

      // The inserted text is read here for its length and shape, then dropped. It is never stored or logged.
      const counts = classify(event);
      if (isEmpty(counts)) return;
      aggregator.add(languageOf(event.document), counts, Date.now());

      if (counts.typed + counts.deleted + counts.composed === 0) return;
      const uri = event.document.uri.toString();
      if (!diagnostics.has(uri)) sample(event.document, false);
      diagnostics.noteTyped(uri);
      lastTyped.set(uri, Date.now());
      live.typed();
      clearTimeout(settleTimers.get(uri));
      settleTimers.set(uri, setTimeout(() => {
        settleTimers.delete(uri);
        sample(event.document, true);
      }, SETTLE_MS));
    }),

    vscode.languages.onDidChangeDiagnostics((event) => {
      for (const uri of new Set(event.uris.map((item) => item.toString()))) {
        const document = vscode.workspace.textDocuments.find((item) => item.uri.toString() === uri);
        if (!document || !counted(document)) continue;
        // Mid-typing noise: the settle timer will take the sample.
        if (settleTimers.has(uri)) continue;
        sample(document, recentlyTyped(uri, ATTRIBUTION_MS));
      }
    }),

    vscode.workspace.onDidSaveTextDocument((document) => {
      if (counted(document)) sample(document, recentlyTyped(document.uri.toString(), ATTRIBUTION_MS));
    }),

    vscode.window.onDidChangeActiveTextEditor((editor) => {
      // A baseline for the document being entered, so later changes have something to compare with.
      if (editor && counted(editor.document)) sample(editor.document, false);
      live.changed(focused());
    }),

    vscode.workspace.onDidCloseTextDocument((document) => {
      const uri = document.uri.toString();
      diagnostics.forget(uri);
      lastTyped.delete(uri);
      clearTimeout(settleTimers.get(uri));
      settleTimers.delete(uri);
    }),

    vscode.window.onDidChangeWindowState((state) => {
      if (!state.focused) flush(true);
      live.changed(focused());
    }),

    vscode.commands.registerCommand("keystat.showWhatIsRecorded", () => {
      const lines = [
        "Keystat for editors records, per language and per minute, only these numbers:",
        "keys typed, single-character deletions, characters inserted without typing, undo steps, composed characters, and how many errors and warnings appeared or cleared in files you typed in.",
        "While this window is open it also keeps one small file saying whether the window is in front, the language of the file in front, and when you last typed in it. The file is removed when the window closes.",
        "It never records code, text, file names, paths or messages, and it has no network code.",
        `Records are appended to: ${directory}`,
        spool.lastError ?? liveFile.lastError
          ? `Problem: ${spool.lastError ?? liveFile.lastError}`
          : "Last write: ok (or nothing written yet).",
      ];
      void vscode.window.showInformationMessage(lines.join("\n"), { modal: true });
    }),
  );

  if (vscode.window.activeTextEditor && counted(vscode.window.activeTextEditor.document)) {
    sample(vscode.window.activeTextEditor.document, false);
  }
  live.changed(focused());
  const timer = setInterval(() => flush(false), FLUSH_MS);
  context.subscriptions.push({
    dispose: () => {
      clearInterval(timer);
      for (const pending of settleTimers.values()) clearTimeout(pending);
      flush(true);
      // A window that is gone vouches for nothing.
      live.dispose();
      liveFile.remove();
    },
  });

  return { flush: () => flush(true), spoolDirectory: directory, liveFile: liveFile.path };
}

export function deactivate(): void {}
