// Appends records to a file the Keystat app reads. No sockets, no network: a file is the whole transport.

import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { SpoolRecord } from "./aggregate";
import { LiveState } from "./live";

/** Where the app looks. `KEYSTAT_SPOOL` overrides it, so tests never touch real data. */
export function spoolDirectory(env: NodeJS.ProcessEnv = process.env): string {
  if (env.KEYSTAT_SPOOL) return env.KEYSTAT_SPOOL;
  return path.join(os.homedir(), "Library", "Application Support", "Keystat", "spool");
}

/** Keystat's own folder must already exist: the extension does not create the app's data folder. */
export function keystatIsPresent(directory: string): boolean {
  return fs.existsSync(path.dirname(directory)) || process.env.KEYSTAT_SPOOL !== undefined;
}

const ROLL_BYTES = 256 * 1024;
/** If the app has not read for a long time, the oldest files of this window are dropped. */
const MAX_FILES = 8;

export class Spool {
  private fileNumber = 0;
  private bytes = 0;
  /** Set when a write failed; shown by the "what is recorded" command instead of failing silently. */
  lastError: string | undefined;

  constructor(private readonly directory: string, private readonly writer: string) {}

  private file(n: number): string {
    return path.join(this.directory, `${this.writer}.${n}.jsonl`);
  }

  available(): boolean {
    return keystatIsPresent(this.directory);
  }

  write(records: SpoolRecord[]): boolean {
    if (records.length === 0) return true;
    if (!this.available()) {
      this.lastError = "The Keystat app's data folder was not found. Is Keystat installed and set up?";
      return false;
    }
    try {
      fs.mkdirSync(this.directory, { recursive: true, mode: 0o700 });
      const text = records.map((record) => JSON.stringify(record) + "\n").join("");
      if (this.bytes > 0 && this.bytes + text.length > ROLL_BYTES) {
        this.fileNumber += 1;
        this.bytes = 0;
        const expired = this.fileNumber - MAX_FILES;
        if (expired >= 0) fs.rmSync(this.file(expired), { force: true });
      }
      fs.appendFileSync(this.file(this.fileNumber), text, { mode: 0o600 });
      this.bytes += text.length;
      this.lastError = undefined;
      return true;
    } catch (error) {
      this.lastError = `Could not write to ${this.directory}: ${error instanceof Error ? error.message : String(error)}`;
      return false;
    }
  }
}

/**
 * `<writer>.live` in the spool folder: this window's live state, replaced whole on every write.
 * A reader sees the old state or the new one, never half of either.
 */
export class LiveFile {
  lastError: string | undefined;
  readonly path: string;

  constructor(private readonly directory: string, writer: string) {
    this.path = path.join(directory, `${writer}.live`);
  }

  /** Nothing is written when Keystat's data folder does not exist, as with the spool. */
  write(state: LiveState): boolean {
    if (!keystatIsPresent(this.directory)) return false;
    const temporary = `${this.path}.tmp`;
    try {
      fs.mkdirSync(this.directory, { recursive: true, mode: 0o700 });
      fs.writeFileSync(temporary, JSON.stringify(state), { mode: 0o600 });
      fs.renameSync(temporary, this.path);
      this.lastError = undefined;
      return true;
    } catch (error) {
      this.lastError = `Could not write ${this.path}: ${error instanceof Error ? error.message : String(error)}`;
      return false;
    }
  }

  remove(): void {
    for (const file of [this.path, `${this.path}.tmp`]) {
      try {
        fs.rmSync(file, { force: true });
      } catch {
        // The app removes a live file that has gone stale.
      }
    }
  }
}
