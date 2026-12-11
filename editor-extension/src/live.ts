// The live state of one editor window, and when to write it. The Keystat app reads it to tell
// typing that landed in a code document from typing elsewhere in the editor (the agent chat box,
// the terminal pane, a search field). It holds a language name, a focus flag and times: no text,
// no file names.

/** The one JSON object in `<writer>.live`. */
export interface LiveState {
  v: 1;
  /** Writer: the same random ID the spool records of this window carry. */
  w: string;
  editor: string;
  /** When this was written, in milliseconds since 1970. */
  ts: number;
  focused: boolean;
  /** Language of the active editor if it shows a counted document, else null. */
  lang: string | null;
  /** When typing last landed in that document, in milliseconds since 1970; 0 if it has not. */
  lastTyped: number;
}

export function liveState(input: {
  writer: string;
  editor: string;
  now: number;
  focused: boolean;
  lang: string | null;
  lastTyped: number | undefined;
}): LiveState {
  return {
    v: 1,
    w: input.writer,
    editor: input.editor,
    ts: input.now,
    focused: input.focused,
    lang: input.lang,
    lastTyped: input.lang === null ? 0 : input.lastTyped ?? 0,
  };
}

/** Typing causes at most one write in this long. */
export const TYPED_WRITE_GAP_MS = 1000;
/** While the window is focused the file is never older than this, so the app can tell the extension is alive. */
export const HEARTBEAT_MS = 5000;

/** The clock and timers, passed in so the schedule can be tested without waiting. */
export interface Timers {
  now(): number;
  set(callback: () => void, ms: number): unknown;
  clear(handle: unknown): void;
}

/**
 * Decides when the live state is written.
 *
 * Changes of focus or of the active editor are written at once. Typing is written at most once per
 * `TYPED_WRITE_GAP_MS`, with a trailing write so the last key press always reaches the file. While
 * the window is focused a heartbeat rewrites the file `HEARTBEAT_MS` after the previous write.
 */
export class LiveSchedule {
  private lastWrite: number | undefined;
  private trailing: unknown;
  private heartbeat: unknown;
  private focused = false;
  private disposed = false;

  constructor(private readonly write: () => void, private readonly timers: Timers) {}

  /** Activation, a focus change or a change of active editor. */
  changed(focused: boolean): void {
    if (this.disposed) return;
    this.focused = focused;
    this.writeNow();
  }

  /** Typing landed in the active document. */
  typed(): void {
    if (this.disposed || this.trailing !== undefined) return;
    const wait = this.lastWrite === undefined ? 0 : this.lastWrite + TYPED_WRITE_GAP_MS - this.timers.now();
    if (wait <= 0) {
      this.writeNow();
      return;
    }
    this.trailing = this.timers.set(() => {
      this.trailing = undefined;
      this.writeNow();
    }, wait);
  }

  /** Stops all timers. Nothing is written afterwards. */
  dispose(): void {
    this.disposed = true;
    this.cancel();
  }

  private cancel(): void {
    if (this.trailing !== undefined) this.timers.clear(this.trailing);
    if (this.heartbeat !== undefined) this.timers.clear(this.heartbeat);
    this.trailing = undefined;
    this.heartbeat = undefined;
  }

  private writeNow(): void {
    // This write carries everything a pending trailing write would have.
    this.cancel();
    this.lastWrite = this.timers.now();
    this.write();
    if (this.focused) this.heartbeat = this.timers.set(() => {
      this.heartbeat = undefined;
      this.writeNow();
    }, HEARTBEAT_MS);
  }
}
