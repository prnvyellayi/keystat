// Per-minute, per-language counters, and error-count changes per document. Integers only.

import { Counts, addCounts, emptyCounts, isEmpty } from "./classify";

export interface DiagnosticDelta {
  errUp: number;
  errDown: number;
  warnUp: number;
  warnDown: number;
}

/** One line of the spool: what happened in one language during one minute. */
export interface SpoolRecord extends Counts, DiagnosticDelta {
  v: 1;
  /** Writer: a random ID for this editor window's lifetime. */
  w: string;
  seq: number;
  /** Start of the minute, in milliseconds since 1970. */
  ts: number;
  editor: string;
  lang: string;
}

interface Bucket {
  counts: Counts;
  delta: DiagnosticDelta;
}

const MINUTE = 60_000;

export class Aggregator {
  private readonly buckets = new Map<string, Bucket>();
  private seq = 0;

  constructor(private readonly writer: string, private readonly editor: string) {}

  private bucket(lang: string, now: number): Bucket {
    const minute = Math.floor(now / MINUTE) * MINUTE;
    const key = `${minute} ${lang}`;
    let bucket = this.buckets.get(key);
    if (!bucket) {
      bucket = { counts: emptyCounts(), delta: { errUp: 0, errDown: 0, warnUp: 0, warnDown: 0 } };
      this.buckets.set(key, bucket);
    }
    return bucket;
  }

  add(lang: string, counts: Counts, now: number): void {
    if (isEmpty(counts)) return;
    addCounts(this.bucket(lang, now).counts, counts);
  }

  addDelta(lang: string, delta: DiagnosticDelta, now: number): void {
    if (delta.errUp + delta.errDown + delta.warnUp + delta.warnDown === 0) return;
    const into = this.bucket(lang, now).delta;
    into.errUp += delta.errUp;
    into.errDown += delta.errDown;
    into.warnUp += delta.warnUp;
    into.warnDown += delta.warnDown;
  }

  /** Records ready to write. Without `everything`, the current minute is held back until it ends. */
  drain(now: number, everything = false): SpoolRecord[] {
    const current = Math.floor(now / MINUTE) * MINUTE;
    const records: SpoolRecord[] = [];
    for (const [key, bucket] of [...this.buckets].sort()) {
      const space = key.indexOf(" ");
      const minute = Number(key.slice(0, space));
      if (!everything && minute >= current) continue;
      this.buckets.delete(key);
      records.push({
        v: 1, w: this.writer, seq: this.seq++, ts: minute, editor: this.editor, lang: key.slice(space + 1),
        ...bucket.counts, ...bucket.delta,
      });
    }
    return records;
  }
}

/** The editor reports at most 1000 problems per file; beyond that a count is a floor. */
export const DIAGNOSTIC_CAP = 1000;

interface DocumentState {
  errors: number;
  warnings: number;
  typedSince: boolean;
}

/**
 * Turns samples of a document's error and warning counts into "appeared" and "cleared" numbers.
 *
 * Only a net change between two samples is known, so one error fixed while another appears reads
 * as nothing. A change is reported only for a document that was typed in since its last sample:
 * errors that move because another file changed, or a language server started, are not yours.
 */
export class DiagnosticTracker {
  private readonly documents = new Map<string, DocumentState>();

  noteTyped(uri: string): void {
    const state = this.documents.get(uri);
    if (state) state.typedSince = true;
  }

  /** True once the document has a baseline to compare against. */
  has(uri: string): boolean {
    return this.documents.has(uri);
  }

  forget(uri: string): void {
    this.documents.delete(uri);
  }

  /**
   * Records a sample. Returns the change to report, or undefined when this sample only sets the
   * baseline: the first sample of a document, or one taken with no typing since the last.
   */
  sample(uri: string, errors: number, warnings: number, attribute: boolean): DiagnosticDelta | undefined {
    errors = Math.min(errors, DIAGNOSTIC_CAP);
    warnings = Math.min(warnings, DIAGNOSTIC_CAP);
    const previous = this.documents.get(uri);
    this.documents.set(uri, { errors, warnings, typedSince: attribute ? false : previous?.typedSince ?? false });
    if (!previous || !previous.typedSince || !attribute) return undefined;
    return {
      errUp: Math.max(0, errors - previous.errors),
      errDown: Math.max(0, previous.errors - errors),
      warnUp: Math.max(0, warnings - previous.warnings),
      warnDown: Math.max(0, previous.warnings - warnings),
    };
  }
}
