import assert from "node:assert/strict";
import { test } from "node:test";
import { classify } from "../classify";

const insert = (text: string) => ({ rangeLength: 0, text });
const remove = (rangeLength: number) => ({ rangeLength, text: "" });
const event = (...contentChanges: { rangeLength: number; text: string }[]) => ({ contentChanges });

test("a single character is one typed key", () => {
  assert.deepEqual(classify(event(insert("a"))), { typed: 1, deleted: 0, other: 0, undo: 0, composed: 0 });
});

test("an auto-closed pair is one key, not two", () => {
  for (const pair of ["()", "[]", "{}", '""', "''", "``"]) {
    assert.equal(classify(event(insert(pair))).typed, 1, pair);
    assert.equal(classify(event(insert(pair))).other, 0, pair);
  }
});

test("Enter with auto-indent is one key", () => {
  assert.equal(classify(event(insert("\n"))).typed, 1);
  assert.equal(classify(event(insert("\n        "))).typed, 1);
  assert.equal(classify(event(insert("\r\n\t"))).typed, 1);
});

test("paste, completion and multi-line inserts are other, by length", () => {
  assert.deepEqual(classify(event(insert("console.log(value)"))), { typed: 0, deleted: 0, other: 18, undo: 0, composed: 0 });
  assert.equal(classify(event(insert("a\nb"))).other, 3);
  assert.equal(classify(event(insert("\n\n"))).other, 2, "two blank lines at once were not one key press");
  assert.equal(classify(event(insert("ab"))).other, 2, "a two-character completion is not typing");
});

test("length is counted in characters, not UTF-16 units", () => {
  assert.equal(classify(event(insert("😀"))).typed, 1);
});

test("one-character deletion counts; bulk deletion is editing and counts as nothing", () => {
  assert.equal(classify(event(remove(1))).deleted, 1);
  assert.deepEqual(classify(event(remove(40))), { typed: 0, deleted: 0, other: 0, undo: 0, composed: 0 });
});

test("undo and redo are labelled by the editor and never count as typing", () => {
  assert.deepEqual(classify({ reason: 1, contentChanges: [insert("a")] }), { typed: 0, deleted: 0, other: 0, undo: 1, composed: 0 });
  assert.equal(classify({ reason: 2, contentChanges: [insert("some long text")] }).other, 0);
});

test("a closer typed over the auto-inserted one is a key press", () => {
  for (const closer of [")", "]", "}", '"', "'"]) {
    assert.deepEqual(classify(event({ rangeLength: 1, text: closer })), { typed: 1, deleted: 0, other: 0, undo: 0, composed: 0 }, closer);
  }
});

test("one character replacing one is composition; one replacing a selection is a key press", () => {
  assert.equal(classify(event({ rangeLength: 1, text: "é" })).composed, 1);
  assert.equal(classify(event({ rangeLength: 12, text: "x" })).typed, 1);
  assert.equal(classify(event({ rangeLength: 3, text: "replacement" })).other, 11);
});

test("several cursors typing the same key is one key press", () => {
  assert.equal(classify(event(insert("a"), insert("a"), insert("a"))).typed, 1);
  assert.equal(classify(event(remove(1), remove(1))).deleted, 1);
});

test("a formatter's mixed edits are other", () => {
  const counts = classify(event(insert("    "), { rangeLength: 2, text: "  \n  " }, insert("x")));
  assert.equal(counts.other, 9);
  assert.equal(counts.typed, 1);
});

test("empty and no-op changes count as nothing", () => {
  assert.deepEqual(classify(event()), { typed: 0, deleted: 0, other: 0, undo: 0, composed: 0 });
  assert.deepEqual(classify(event(insert(""))), { typed: 0, deleted: 0, other: 0, undo: 0, composed: 0 });
});
