// Runs inside a real editor's extension host (see scripts/host-test.sh). It types, pastes, undoes
// and deletes in a scratch Python file, then checks what the extension wrote to a scratch spool.
// It also records the shape of every change event (lengths only, never text) so the classifier's
// assumptions can be checked against what this editor actually emits.

import * as fs from "node:fs";
import * as path from "node:path";
import * as vscode from "vscode";

const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

export async function run(): Promise<void> {
  const out = process.env.KEYSTAT_TEST_OUT!;
  const result: Record<string, unknown> = { editor: vscode.env.appName, version: vscode.version };
  try {
    const extension = vscode.extensions.getExtension("keystat.keystat-editor");
    if (!extension) throw new Error("extension not found");
    const api = await extension.activate();

    const file = path.join(process.env.KEYSTAT_TEST_WORKDIR!, "sample.py");
    fs.writeFileSync(file, "");
    const editor = await vscode.window.showTextDocument(await vscode.workspace.openTextDocument(file));
    await pause(500);

    const shapes: Record<string, [number, number][]> = {};
    let step = "setup";
    const listener = vscode.workspace.onDidChangeTextDocument((event) => {
      if (event.document !== editor.document) return;
      (shapes[step] ??= []).push(...event.contentChanges.map((c): [number, number] => [c.rangeLength, c.text.length]));
    });
    const type = (text: string) => vscode.commands.executeCommand("type", { text });

    step = "five letters";
    for (const letter of "value") await type(letter);
    step = "open bracket";
    await type("(");
    step = "close bracket typed over";
    await type(")");
    step = "enter";
    await type("\n");
    step = "paste-like insert of 40";
    await editor.edit((builder) => builder.insert(editor.selection.active, "x".repeat(40)));
    step = "undo";
    await vscode.commands.executeCommand("undo");
    step = "letter then backspace";
    await type("q");
    await vscode.commands.executeCommand("deleteLeft");
    listener.dispose();
    // Typing is written to the live file at most once a second, with a trailing write.
    await pause(1300);
    const typedBy = Date.now();
    const readLive = () => JSON.parse(fs.readFileSync(api.liveFile, "utf8"));
    const live = readLive();
    result.live = {
      afterTypingInPython: live,
      fileMode: (fs.statSync(api.liveFile).mode & 0o777).toString(8),
      bytes: fs.statSync(api.liveFile).size,
      msFromLastTypedToRead: typedBy - live.lastTyped,
    };
    if (live.lang !== "python") throw new Error(`live file: expected lang python, got ${live.lang}`);
    if (!(live.lastTyped > typedBy - 10_000 && live.lastTyped <= typedBy)) throw new Error("live file: lastTyped is not the time of the typing just done");
    if (live.ts < live.lastTyped) throw new Error("live file: written before the last typed event");

    // An untitled document is not a counted one: the extension must not vouch for a language there.
    await vscode.window.showTextDocument(await vscode.workspace.openTextDocument({ language: "markdown", content: "" }));
    await pause(300);
    (result.live as Record<string, unknown>).inUntitledDocument = readLive();
    if (readLive().lang !== null || readLive().lastTyped !== 0) throw new Error("live file: an untitled document was reported as a counted one");

    // Error tracking, with the editor's built-in JSON language server: break the file, then fix it.
    const jsonFile = path.join(process.env.KEYSTAT_TEST_WORKDIR!, "sample.json");
    fs.writeFileSync(jsonFile, "{}\n");
    const jsonEditor = await vscode.window.showTextDocument(await vscode.workspace.openTextDocument(jsonFile));
    const errorCount = () => vscode.languages.getDiagnostics(jsonEditor.document.uri)
      .filter((d) => d.severity === vscode.DiagnosticSeverity.Error).length;
    await pause(2500);
    const timeline: Record<string, number> = { "valid file opened": errorCount() };
    jsonEditor.selection = new vscode.Selection(0, 1, 0, 1);
    for (const key of ['"', "a", '"', ":"]) await type(key);
    await pause(4000);
    timeline["after typing a key with no value"] = errorCount();
    await type("1");
    await pause(4000);
    timeline["after typing the value"] = errorCount();
    result.jsonErrors = timeline;
    (result.live as Record<string, unknown>).afterTypingInJson = readLive();

    result.focused = vscode.window.state.focused;
    result.languageId = editor.document.languageId;
    result.shapes = shapes;
    api.flush();
    const directory: string = api.spoolDirectory;
    const records = fs.readdirSync(directory)
      .filter((name) => name.endsWith(".jsonl"))
      .flatMap((name) => fs.readFileSync(path.join(directory, name), "utf8").trimEnd().split("\n"))
      .filter((line) => line.length > 0)
      .map((line) => JSON.parse(line));
    result.records = records;
    const sum = (field: string) => records.reduce((total, record) => total + record[field], 0);
    result.totals = { typed: sum("typed"), deleted: sum("deleted"), other: sum("other"), undo: sum("undo") };
    result.ok = true;
  } catch (error) {
    result.ok = false;
    result.error = error instanceof Error ? `${error.message}\n${error.stack}` : String(error);
  } finally {
    fs.writeFileSync(out, JSON.stringify(result, null, 2));
  }
  await vscode.commands.executeCommand("workbench.action.closeWindow");
}
