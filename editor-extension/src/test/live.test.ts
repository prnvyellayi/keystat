import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { test } from "node:test";
import { HEARTBEAT_MS, LiveSchedule, TYPED_WRITE_GAP_MS, Timers, liveState } from "../live";
import { LiveFile } from "../spool";

/** A clock that only moves when told to, with timers that fire in order as it passes them. */
class FakeTimers implements Timers {
  time = 1_000_000;
  private next = 0;
  private readonly timers = new Map<number, { at: number; callback: () => void }>();

  now = () => this.time;
  set = (callback: () => void, ms: number) => {
    this.timers.set(this.next, { at: this.time + ms, callback });
    return this.next++;
  };
  clear = (handle: unknown) => {
    this.timers.delete(handle as number);
  };

  advance(ms: number): void {
    const end = this.time + ms;
    for (;;) {
      const due = [...this.timers.entries()].filter(([, timer]) => timer.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      this.timers.delete(due[0]);
      this.time = due[1].at;
      due[1].callback();
    }
    this.time = end;
  }

  get pending(): number {
    return this.timers.size;
  }
}

function schedule() {
  const timers = new FakeTimers();
  const writes: number[] = [];
  const live = new LiveSchedule(() => writes.push(timers.time - 1_000_000), timers);
  return { timers, writes, live };
}

test("focus and editor changes are written at once", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(10);
  live.changed(true);
  timers.advance(10);
  live.changed(false);
  assert.deepEqual(writes, [0, 10, 20]);
});

test("typing is written at most once a second, and the last key press is never lost", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(2000);
  writes.length = 0;

  // Ten key presses 150 ms apart, starting two seconds after the last write.
  for (let key = 0; key < 10; key += 1) {
    live.typed();
    timers.advance(150);
  }
  assert.deepEqual(writes, [2000, 3000], "the first at once, then one a second");
  // The last key was at 3350; the trailing write comes after it.
  timers.advance(TYPED_WRITE_GAP_MS);
  assert.deepEqual(writes, [2000, 3000, 4000]);
});

test("a single key press shortly after a write is written when the second is up", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(300);
  live.typed();
  assert.deepEqual(writes, [0]);
  timers.advance(699);
  assert.deepEqual(writes, [0]);
  timers.advance(1);
  assert.deepEqual(writes, [0, 1000]);
});

test("the first key press is written at once even before any other write", () => {
  const { writes, live } = schedule();
  live.typed();
  assert.deepEqual(writes, [0]);
});

test("a focused window writes a heartbeat five seconds after its last write", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(3 * HEARTBEAT_MS + 10);
  assert.deepEqual(writes, [0, 5000, 10_000, 15_000]);

  // Typing counts as a write: the heartbeat is measured from it.
  timers.advance(2000);
  live.typed();
  timers.advance(HEARTBEAT_MS - 1);
  assert.deepEqual(writes.slice(4), [17_010]);
  timers.advance(1);
  assert.deepEqual(writes.slice(4), [17_010, 22_010]);
});

test("a window that lost focus writes once and then stays quiet", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(1200);
  live.changed(false);
  timers.advance(60_000);
  assert.deepEqual(writes, [0, 1200]);
  assert.equal(timers.pending, 0);

  live.changed(true);
  timers.advance(HEARTBEAT_MS);
  assert.deepEqual(writes.slice(2), [61_200, 66_200], "the heartbeat resumes with focus");
});

test("a change written while a trailing write is pending replaces it", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(100);
  live.typed();
  timers.advance(100);
  live.changed(false);
  timers.advance(5000);
  assert.deepEqual(writes, [0, 200], "the blur write carried the typing; nothing follows it");
});

test("nothing is written after dispose", () => {
  const { timers, writes, live } = schedule();
  live.changed(true);
  timers.advance(100);
  live.typed();
  live.dispose();
  timers.advance(60_000);
  live.typed();
  live.changed(true);
  assert.deepEqual(writes, [0]);
  assert.equal(timers.pending, 0);
});

const writer = "11111111-2222-3333-4444-555555555555";

test("the state has exactly the agreed fields and stays small", () => {
  const state = liveState({ writer, editor: "cursor", now: 1_796_800_000_000, focused: true, lang: "python", lastTyped: 1_796_799_999_000 });
  assert.deepEqual(state, { v: 1, w: writer, editor: "cursor", ts: 1_796_800_000_000, focused: true, lang: "python", lastTyped: 1_796_799_999_000 });
  const longest = liveState({ writer, editor: "vscodium", now: 1_796_800_000_000, focused: false, lang: "x".repeat(40), lastTyped: 1_796_799_999_000 });
  assert.ok(JSON.stringify(longest).length < 512);
});

test("without a counted document there is no language and no typing time", () => {
  const none = liveState({ writer, editor: "vscode", now: 5, focused: true, lang: null, lastTyped: 4 });
  assert.equal(none.lang, null);
  assert.equal(none.lastTyped, 0);
  assert.equal(liveState({ writer, editor: "vscode", now: 5, focused: true, lang: "go", lastTyped: undefined }).lastTyped, 0);
});

test("the live file is replaced whole, is private, and can be removed", () => {
  const directory = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "keystat-live-")), "spool");
  process.env.KEYSTAT_SPOOL = directory;
  try {
    const file = new LiveFile(directory, writer);
    const state = liveState({ writer, editor: "vscode", now: 10, focused: true, lang: "python", lastTyped: 9 });
    assert.equal(file.write(state), true);
    assert.equal(file.write({ ...state, ts: 20, focused: false }), true);
    assert.deepEqual(fs.readdirSync(directory), [`${writer}.live`], "no temporary file is left behind");
    assert.deepEqual(JSON.parse(fs.readFileSync(file.path, "utf8")), { ...state, ts: 20, focused: false });
    assert.equal(fs.statSync(file.path).mode & 0o777, 0o600);
    file.remove();
    assert.deepEqual(fs.readdirSync(directory), []);
    file.remove();
  } finally {
    delete process.env.KEYSTAT_SPOOL;
    fs.rmSync(path.dirname(directory), { recursive: true, force: true });
  }
});

test("nothing is written when Keystat's data folder does not exist", () => {
  const missing = path.join(os.tmpdir(), `keystat-absent-${process.pid}`, "Keystat", "spool");
  const saved = process.env.KEYSTAT_SPOOL;
  delete process.env.KEYSTAT_SPOOL;
  try {
    const file = new LiveFile(missing, writer);
    assert.equal(file.write(liveState({ writer, editor: "vscode", now: 10, focused: true, lang: null, lastTyped: undefined })), false);
    assert.equal(fs.existsSync(path.dirname(path.dirname(missing))), false);
  } finally {
    if (saved !== undefined) process.env.KEYSTAT_SPOOL = saved;
  }
});
