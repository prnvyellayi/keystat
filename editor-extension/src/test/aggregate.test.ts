import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { test } from "node:test";
import { Aggregator, DiagnosticTracker } from "../aggregate";
import { Spool, spoolDirectory } from "../spool";

const typed = (n: number) => ({ typed: n, deleted: 0, other: 0, undo: 0, composed: 0 });
const MINUTE = 60_000;

test("counts are grouped per minute and per language, and the current minute is held back", () => {
  const aggregator = new Aggregator("w", "vscode");
  aggregator.add("python", typed(3), 10 * MINUTE + 5);
  aggregator.add("python", typed(2), 10 * MINUTE + 900);
  aggregator.add("swift", typed(1), 10 * MINUTE + 950);
  aggregator.add("python", typed(7), 11 * MINUTE + 1);

  const finished = aggregator.drain(11 * MINUTE + 30_000);
  assert.deepEqual(finished.map((r) => [r.ts, r.lang, r.typed, r.seq]), [[10 * MINUTE, "python", 5, 0], [10 * MINUTE, "swift", 1, 1]]);
  assert.deepEqual(aggregator.drain(11 * MINUTE + 30_000), [], "nothing is written twice");

  const rest = aggregator.drain(11 * MINUTE + 30_000, true);
  assert.deepEqual(rest.map((r) => [r.lang, r.typed, r.seq]), [["python", 7, 2]]);
});

test("a record carries counts and nothing that could hold text", () => {
  const aggregator = new Aggregator("writer-id", "cursor");
  aggregator.add("typescript", { typed: 4, deleted: 1, other: 30, undo: 2, composed: 0 }, 5);
  aggregator.addDelta("typescript", { errUp: 2, errDown: 1, warnUp: 0, warnDown: 3 }, 5);
  const [record] = aggregator.drain(0, true);
  assert.deepEqual(Object.keys(record).sort(), [
    "composed", "deleted", "editor", "errDown", "errUp", "lang", "other", "seq", "ts", "typed", "undo", "v", "w", "warnDown", "warnUp",
  ]);
  for (const [key, value] of Object.entries(record)) {
    if (!["w", "editor", "lang"].includes(key)) assert.equal(typeof value, "number", key);
  }
});

test("error changes are reported only for documents typed in since the last sample", () => {
  const tracker = new DiagnosticTracker();
  assert.equal(tracker.sample("a", 2, 1, true), undefined, "the first sample only sets the baseline");

  // Errors moved, but nothing was typed here: another file changed, or the server restarted.
  assert.equal(tracker.sample("a", 5, 1, true), undefined);

  tracker.noteTyped("a");
  assert.deepEqual(tracker.sample("a", 3, 4, true), { errUp: 0, errDown: 2, warnUp: 3, warnDown: 0 });
  assert.equal(tracker.sample("a", 0, 0, true), undefined, "one report per stretch of typing");
});

test("a sample taken without attribution moves the baseline and keeps the typing pending", () => {
  const tracker = new DiagnosticTracker();
  tracker.sample("a", 1, 0, false);
  tracker.noteTyped("a");
  assert.equal(tracker.sample("a", 4, 0, false), undefined);
  assert.deepEqual(tracker.sample("a", 6, 0, true), { errUp: 2, errDown: 0, warnUp: 0, warnDown: 0 });
});

test("counts above the editor's cap are floored at the cap", () => {
  const tracker = new DiagnosticTracker();
  tracker.sample("a", 0, 0, false);
  tracker.noteTyped("a");
  assert.equal(tracker.sample("a", 5000, 0, true)?.errUp, 1000);
});

test("the spool appends one JSON line per record, in owner-only files", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "keystat-spool-"));
  const target = path.join(directory, "spool");
  const spool = new Spool(target, "11111111-2222-3333-4444-555555555555");
  const aggregator = new Aggregator("11111111-2222-3333-4444-555555555555", "vscode");
  aggregator.add("python", typed(3), 5);
  assert.equal(spool.write(aggregator.drain(0, true)), true);
  aggregator.add("python", typed(1), 5);
  assert.equal(spool.write(aggregator.drain(0, true)), true);

  const file = path.join(target, "11111111-2222-3333-4444-555555555555.0.jsonl");
  const lines = fs.readFileSync(file, "utf8").trimEnd().split("\n").map((line) => JSON.parse(line));
  assert.deepEqual(lines.map((line) => [line.seq, line.typed]), [[0, 3], [1, 1]]);
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(target).mode & 0o777, 0o700);
  fs.rmSync(directory, { recursive: true });
});

test("the spool refuses to create the app's data folder when Keystat is not installed", () => {
  const missing = path.join(os.tmpdir(), `keystat-missing-${process.pid}`, "Keystat", "spool");
  const saved = process.env.KEYSTAT_SPOOL;
  delete process.env.KEYSTAT_SPOOL;
  try {
    const spool = new Spool(missing, "w");
    const aggregator = new Aggregator("w", "vscode");
    aggregator.add("python", typed(1), 5);
    assert.equal(spool.write(aggregator.drain(0, true)), false);
    assert.match(spool.lastError ?? "", /not found/);
    assert.equal(fs.existsSync(path.dirname(missing)), false);
  } finally {
    if (saved !== undefined) process.env.KEYSTAT_SPOOL = saved;
  }
});

test("KEYSTAT_SPOOL overrides the spool location", () => {
  assert.equal(spoolDirectory({ KEYSTAT_SPOOL: "/tmp/x" }), "/tmp/x");
  assert.match(spoolDirectory({}), /Library\/Application Support\/Keystat\/spool$/);
});
