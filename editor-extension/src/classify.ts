// Decides, from the shape of an edit alone, whether it was typed.
//
// The editor does not say who made an edit: only undo and redo are labelled. So a change counts
// as typing only when it has the narrow shape one key press produces, and everything else is
// "other inserted" text. That bucket is never called AI: paste, completion, snippets, formatters
// and agent edits all look the same from here. Under-counting typing is the safe direction.
//
// The filter rules follow the approach of typing-speed-vscode (MIT, willtheorangeguy) and the
// findings in the design research for this extension. Nothing here keeps the inserted text.

export interface ChangeLike {
  readonly rangeLength: number;
  readonly text: string;
}

export interface ChangeEventLike {
  /** 1 is undo and 2 is redo in the VS Code API; anything else is unlabelled. */
  readonly reason?: number;
  readonly contentChanges: readonly ChangeLike[];
}

export interface Counts {
  /** Key presses that put a character in the document. */
  typed: number;
  /** Single-character deletions. */
  deleted: number;
  /** Characters that arrived without being typed: paste, completion, snippet, formatter, agent. */
  other: number;
  /** Undo and redo steps. */
  undo: number;
  /** One character replacing one: input-method composition, accents, dead keys. */
  composed: number;
}

export function emptyCounts(): Counts {
  return { typed: 0, deleted: 0, other: 0, undo: 0, composed: 0 };
}

export function addCounts(into: Counts, from: Counts): void {
  into.typed += from.typed;
  into.deleted += from.deleted;
  into.other += from.other;
  into.undo += from.undo;
  into.composed += from.composed;
}

export function isEmpty(counts: Counts): boolean {
  return counts.typed + counts.deleted + counts.other + counts.undo + counts.composed === 0;
}

const UNDO = 1;
const REDO = 2;
// One key press with auto-closing on inserts the pair.
const AUTO_PAIRS = new Set(["()", "[]", "{}", '""', "''", "``", "<>"]);
// Typing a closer over the one the editor inserted arrives as that character replacing itself
// (seen in VS Code 1.103: one character replaced by one).
const CLOSERS = new Set([")", "]", "}", '"', "'", "`", ">"]);

type Shape = "typed" | "deleted" | "composed" | "ignored" | { other: number };

function shapeOf(change: ChangeLike): Shape {
  const text = change.text.replace(/\r\n/g, "\n");
  const length = Array.from(text).length;
  if (change.rangeLength === 0) {
    if (length === 0) return "ignored";
    if (length === 1 || AUTO_PAIRS.has(text)) return "typed";
    // Enter with auto-indent: one newline and nothing but whitespace.
    if (text.split("\n").length === 2 && text.trim() === "") return "typed";
    return { other: length };
  }
  if (length === 0) {
    // Selecting text and deleting it, cutting, or deleting a word is editing, not a typing slip.
    return change.rangeLength === 1 ? "deleted" : "ignored";
  }
  if (length === 1) {
    // One character over a selection is a key press, and so is a closer typed over an auto-inserted
    // one. Any other single character replacing another is input-method composition.
    return change.rangeLength === 1 && !CLOSERS.has(text) ? "composed" : "typed";
  }
  return { other: length };
}

export function classify(event: ChangeEventLike): Counts {
  const counts = emptyCounts();
  if (event.reason === UNDO || event.reason === REDO) {
    counts.undo = 1;
    return counts;
  }
  const shapes = event.contentChanges.map(shapeOf).filter((shape) => shape !== "ignored");
  if (shapes.length === 0) return counts;

  // Several cursors typing the same key is still one key press.
  const first = shapes[0];
  if (shapes.length > 1 && typeof first === "string" && shapes.every((shape) => shape === first)) {
    if (first === "typed") counts.typed = 1;
    else if (first === "deleted") counts.deleted = 1;
    else if (first === "composed") counts.composed = 1;
    return counts;
  }
  for (const shape of shapes) {
    if (shape === "typed") counts.typed += 1;
    else if (shape === "deleted") counts.deleted += 1;
    else if (shape === "composed") counts.composed += 1;
    else if (typeof shape === "object") counts.other += shape.other;
  }
  return counts;
}
