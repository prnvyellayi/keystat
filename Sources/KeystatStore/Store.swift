import Foundation
import KeystatCore

public struct KeyStatRow: Equatable, Sendable {
    public var keyCode: UInt16
    public var char: String
    public var stat: KeyStat
}

public struct BigramRow: Equatable, Sendable {
    public var bigram: String
    public var stat: BigramStat
}

/// One table of the database, described for the "What we store" screen.
public struct TableInventory: Equatable, Sendable {
    public var table: String
    public var title: String
    public var explanation: String
    public var rows: Int
    public var firstDay: String?
    public var lastDay: String?
}

public struct TableSample: Equatable, Sendable {
    public var columns: [String]
    public var rows: [[String]]
}

/// The on-disk store. It holds aggregates and settings; there is no column anywhere for typed text.
///
/// Each process opens its own `Store`. SQLite's WAL mode lets the agent write while the dashboard
/// and CLI read.
public final class Store {
    /// `KEYSTAT_DB` overrides the location, for tests and simulated data.
    public static var defaultURL: URL {
        if let override = ProcessInfo.processInfo.environment["KEYSTAT_DB"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return dataDirectory.appendingPathComponent("keystat.sqlite")
    }

    public static var dataDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keystat", isDirectory: true)
    }

    /// Posted between processes when settings change, so the agent applies them at once.
    public static let settingsChanged = Notification.Name("app.keystat.settings-changed")

    public static func notifySettingsChanged() {
        DistributedNotificationCenter.default().postNotificationName(
            settingsChanged, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    public let url: URL
    /// Internal, not private, so the extensions of `Store` in this module's other files can query.
    let db: Database

    public init(url: URL = Store.defaultURL) throws {
        self.url = url
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        db = try Database(path: url.path)
        try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;")
        try migrate()
        // Readable by the owner only. SQLite creates the -wal and -shm side files with the process
        // umask, and the write-ahead log holds the same aggregates, so they are restricted too.
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path + suffix)
        }
    }

    /// The schema version this build reads and writes, kept in `PRAGMA user_version`.
    /// Version 0 is the first schema, from before versions were recorded.
    static let schemaVersion = 7

    private func schemaVersion() throws -> Int {
        try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
    }

    private func hasColumn(_ column: String, in table: String) throws -> Bool {
        try db.query("SELECT 1 FROM pragma_table_info(?) WHERE name = ?", [.text(table), .text(column)]) { _ in true }.first ?? false
    }

    private func migrate() throws {
        guard try schemaVersion() < Self.schemaVersion else { return }
        // Several processes open the database; the write lock lets only one of them migrate.
        try db.transaction {
            guard try schemaVersion() < Self.schemaVersion else { return }
            try createTables()
            // Tables created by the version 0 schema lack the columns added since. Rows saved
            // before keep the default of 0.
            let added = [
                ("hourly", "clean_chars", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "session_s", "REAL NOT NULL DEFAULT 0"),
                ("bursts", "clean_chars", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "lines", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "arrow_runs", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "arrow_run_keys", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "delete_runs", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "delete_run_keys", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "call_s", "REAL NOT NULL DEFAULT 0"),
                ("hourly", "call_chars", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "wrong_chars", "INTEGER NOT NULL DEFAULT 0"),
                ("bursts", "wrong_chars", "INTEGER NOT NULL DEFAULT 0"),
                ("hourly", "wrong_words", "INTEGER NOT NULL DEFAULT 0"),
                ("bursts", "wrong_words", "INTEGER NOT NULL DEFAULT 0"),
            ]
            for (table, column, type) in added where try !hasColumn(column, in: table) {
                try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(type)")
            }
            try db.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    /// Creates whatever tables are missing, in the current schema.
    private func createTables() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS hourly(
            day TEXT NOT NULL, hour INTEGER NOT NULL, mode TEXT NOT NULL,
            active_s REAL NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
            words INTEGER NOT NULL DEFAULT 0, clean_words INTEGER NOT NULL DEFAULT 0,
            nav_keys INTEGER NOT NULL DEFAULT 0, shortcut_keys INTEGER NOT NULL DEFAULT 0,
            nav_s REAL NOT NULL DEFAULT 0, correction_s REAL NOT NULL DEFAULT 0,
            iki_n INTEGER NOT NULL DEFAULT 0, iki_sum REAL NOT NULL DEFAULT 0, iki_sumsq REAL NOT NULL DEFAULT 0,
            clean_chars INTEGER NOT NULL DEFAULT 0, session_s REAL NOT NULL DEFAULT 0,
            lines INTEGER NOT NULL DEFAULT 0,
            arrow_runs INTEGER NOT NULL DEFAULT 0, arrow_run_keys INTEGER NOT NULL DEFAULT 0,
            delete_runs INTEGER NOT NULL DEFAULT 0, delete_run_keys INTEGER NOT NULL DEFAULT 0,
            call_s REAL NOT NULL DEFAULT 0, call_chars INTEGER NOT NULL DEFAULT 0,
            wrong_chars INTEGER NOT NULL DEFAULT 0, wrong_words INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(day, hour, mode)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS key_stats(
            day TEXT NOT NULL, mode TEXT NOT NULL, key_code INTEGER NOT NULL, char TEXT NOT NULL,
            presses INTEGER NOT NULL DEFAULT 0, errors INTEGER NOT NULL DEFAULT 0, cost_s REAL NOT NULL DEFAULT 0,
            PRIMARY KEY(day, mode, key_code, char)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS bigram_stats(
            day TEXT NOT NULL, bigram TEXT NOT NULL,
            count INTEGER NOT NULL DEFAULT 0, errors INTEGER NOT NULL DEFAULT 0,
            cost_s REAL NOT NULL DEFAULT 0, interval_s REAL NOT NULL DEFAULT 0,
            PRIMARY KEY(day, bigram)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS bursts(
            id INTEGER PRIMARY KEY, start_ts REAL NOT NULL, day TEXT NOT NULL, duration_s REAL NOT NULL,
            mode TEXT NOT NULL, chars INTEGER NOT NULL, deleted INTEGER NOT NULL,
            words INTEGER NOT NULL, clean_words INTEGER NOT NULL, clean_chars INTEGER NOT NULL DEFAULT 0,
            wrong_chars INTEGER NOT NULL DEFAULT 0, wrong_words INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX IF NOT EXISTS bursts_day ON bursts(day);
        CREATE TABLE IF NOT EXISTS blind(
            day TEXT NOT NULL, hour INTEGER NOT NULL, holder TEXT NOT NULL, seconds REAL NOT NULL DEFAULT 0,
            PRIMARY KEY(day, hour, holder)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS editor_stats(
            day TEXT NOT NULL, hour INTEGER NOT NULL, editor TEXT NOT NULL, lang TEXT NOT NULL,
            typed INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, other INTEGER NOT NULL DEFAULT 0,
            undo INTEGER NOT NULL DEFAULT 0, composed INTEGER NOT NULL DEFAULT 0,
            err_up INTEGER NOT NULL DEFAULT 0, err_down INTEGER NOT NULL DEFAULT 0,
            warn_up INTEGER NOT NULL DEFAULT 0, warn_down INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(day, hour, editor, lang)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS editor_ingest(
            writer TEXT NOT NULL, file INTEGER NOT NULL, offset INTEGER NOT NULL,
            PRIMARY KEY(writer, file)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS keyboard_stats(
            day TEXT NOT NULL, keyboard TEXT NOT NULL, layout TEXT NOT NULL, layout_name TEXT NOT NULL DEFAULT '',
            active_s REAL NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
            words INTEGER NOT NULL DEFAULT 0, clean_words INTEGER NOT NULL DEFAULT 0,
            clean_chars INTEGER NOT NULL DEFAULT 0, lines INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(day, keyboard, layout)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS practice(
            day TEXT NOT NULL, pair TEXT NOT NULL,
            drills INTEGER NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0,
            errors INTEGER NOT NULL DEFAULT 0, seconds REAL NOT NULL DEFAULT 0,
            PRIMARY KEY(day, pair)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS synced_hourly(
            machine TEXT NOT NULL, label TEXT NOT NULL, day TEXT NOT NULL, hour INTEGER NOT NULL, mode TEXT NOT NULL,
            active_s REAL NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
            words INTEGER NOT NULL DEFAULT 0, clean_words INTEGER NOT NULL DEFAULT 0,
            nav_keys INTEGER NOT NULL DEFAULT 0, shortcut_keys INTEGER NOT NULL DEFAULT 0,
            nav_s REAL NOT NULL DEFAULT 0, correction_s REAL NOT NULL DEFAULT 0,
            iki_n INTEGER NOT NULL DEFAULT 0, iki_sum REAL NOT NULL DEFAULT 0, iki_sumsq REAL NOT NULL DEFAULT 0,
            clean_chars INTEGER NOT NULL DEFAULT 0, session_s REAL NOT NULL DEFAULT 0,
            lines INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(machine, day, hour, mode)) WITHOUT ROWID;
        """)
    }

    // MARK: - Writing aggregates

    /// Adds the deltas to what is stored. All or nothing.
    public func save(_ deltas: PendingDeltas) throws {
        guard !deltas.isEmpty else { return }
        try db.transaction {
            for (key, t) in deltas.hourly {
                try db.run("""
                INSERT INTO hourly(day, hour, mode, active_s, chars, deleted, words, clean_words, nav_keys,
                    shortcut_keys, nav_s, correction_s, iki_n, iki_sum, iki_sumsq, clean_chars, session_s, lines,
                    arrow_runs, arrow_run_keys, delete_runs, delete_run_keys, call_s, call_chars, wrong_chars, wrong_words)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(day, hour, mode) DO UPDATE SET
                    active_s = active_s + excluded.active_s, chars = chars + excluded.chars,
                    deleted = deleted + excluded.deleted, words = words + excluded.words,
                    clean_words = clean_words + excluded.clean_words, nav_keys = nav_keys + excluded.nav_keys,
                    shortcut_keys = shortcut_keys + excluded.shortcut_keys, nav_s = nav_s + excluded.nav_s,
                    correction_s = correction_s + excluded.correction_s, iki_n = iki_n + excluded.iki_n,
                    iki_sum = iki_sum + excluded.iki_sum, iki_sumsq = iki_sumsq + excluded.iki_sumsq,
                    clean_chars = clean_chars + excluded.clean_chars, session_s = session_s + excluded.session_s,
                    lines = lines + excluded.lines,
                    arrow_runs = arrow_runs + excluded.arrow_runs,
                    arrow_run_keys = arrow_run_keys + excluded.arrow_run_keys,
                    delete_runs = delete_runs + excluded.delete_runs,
                    delete_run_keys = delete_run_keys + excluded.delete_run_keys,
                    call_s = call_s + excluded.call_s, call_chars = call_chars + excluded.call_chars,
                    wrong_chars = wrong_chars + excluded.wrong_chars,
                    wrong_words = wrong_words + excluded.wrong_words
                """, [
                    .text(key.day), .int(key.hour), .text(key.modeID),
                    .double(t.activeSeconds), .int(t.chars), .int(t.deleted), .int(t.words), .int(t.cleanWords),
                    .int(t.navKeys), .int(t.shortcutKeys), .double(t.navSeconds), .double(t.correctionSeconds),
                    .int(t.ikiCount), .double(t.ikiSum), .double(t.ikiSumSq),
                    .int(t.cleanChars), .double(t.sessionSeconds), .int(t.lines),
                    .int(t.arrowRuns), .int(t.arrowRunKeys), .int(t.deleteRuns), .int(t.deleteRunKeys),
                    .double(t.callSeconds), .int(t.callChars),
                    .int(t.wrongChars), .int(t.wrongWords),
                ])
            }
            for (key, s) in deltas.keys {
                try db.run("""
                INSERT INTO key_stats(day, mode, key_code, char, presses, errors, cost_s) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(day, mode, key_code, char) DO UPDATE SET
                    presses = presses + excluded.presses, errors = errors + excluded.errors,
                    cost_s = cost_s + excluded.cost_s
                """, [
                    .text(key.day), .text(key.modeID), .int(Int(key.keyCode)), .text(key.char),
                    .int(s.presses), .int(s.errors), .double(s.costSeconds),
                ])
            }
            for (key, s) in deltas.bigrams {
                try db.run("""
                INSERT INTO bigram_stats(day, bigram, count, errors, cost_s, interval_s) VALUES(?,?,?,?,?,?)
                ON CONFLICT(day, bigram) DO UPDATE SET
                    count = count + excluded.count, errors = errors + excluded.errors,
                    cost_s = cost_s + excluded.cost_s, interval_s = interval_s + excluded.interval_s
                """, [
                    .text(key.day), .text(key.bigram), .int(s.count), .int(s.errors),
                    .double(s.costSeconds), .double(s.intervalSeconds),
                ])
            }
            try saveKeyboards(deltas.keyboards)
            for b in deltas.bursts {
                try db.run("""
                INSERT INTO bursts(start_ts, day, duration_s, mode, chars, deleted, words, clean_words, clean_chars, wrong_chars, wrong_words)
                VALUES(?,?,?,?,?,?,?,?,?,?,?)
                """, [
                    .double(b.start.timeIntervalSince1970), .text(b.day), .double(b.duration), .text(b.modeID),
                    .int(b.chars), .int(b.deleted), .int(b.words), .int(b.cleanWords), .int(b.cleanChars), .int(b.wrongChars), .int(b.wrongWords),
                ])
            }
        }
    }

    // MARK: - Reading aggregates

    static let sums = """
    SUM(active_s), SUM(chars), SUM(deleted), SUM(words), SUM(clean_words), SUM(nav_keys), SUM(shortcut_keys),
    SUM(nav_s), SUM(correction_s), SUM(iki_n), SUM(iki_sum), SUM(iki_sumsq), SUM(clean_chars), SUM(session_s),
    SUM(lines), SUM(arrow_runs), SUM(arrow_run_keys), SUM(delete_runs), SUM(delete_run_keys),
    SUM(call_s), SUM(call_chars), SUM(wrong_chars), SUM(wrong_words)
    """

    static func totals(_ row: Row, from first: Int32) -> Totals {
        var t = Totals()
        t.activeSeconds = row.double(first)
        t.chars = row.int(first + 1)
        t.deleted = row.int(first + 2)
        t.words = row.int(first + 3)
        t.cleanWords = row.int(first + 4)
        t.navKeys = row.int(first + 5)
        t.shortcutKeys = row.int(first + 6)
        t.navSeconds = row.double(first + 7)
        t.correctionSeconds = row.double(first + 8)
        t.ikiCount = row.int(first + 9)
        t.ikiSum = row.double(first + 10)
        t.ikiSumSq = row.double(first + 11)
        t.cleanChars = row.int(first + 12)
        t.sessionSeconds = row.double(first + 13)
        t.lines = row.int(first + 14)
        t.arrowRuns = row.int(first + 15)
        t.arrowRunKeys = row.int(first + 16)
        t.deleteRuns = row.int(first + 17)
        t.deleteRunKeys = row.int(first + 18)
        t.callSeconds = row.double(first + 19)
        t.callChars = row.int(first + 20)
        t.wrongChars = row.int(first + 21)
        t.wrongWords = row.int(first + 22)
        return t
    }

    /// `mode` keeps one mode. Otherwise `modes`, when given, keeps the listed modes; an empty list
    /// matches nothing.
    private func filter(_ range: DayRange, mode: String?, modes: [String]? = nil) -> (sql: String, values: [SQLValue]) {
        var sql = "day BETWEEN ? AND ?"
        var values: [SQLValue] = [.text(range.from), .text(range.to)]
        if let mode {
            sql += " AND mode = ?"
            values.append(.text(mode))
        } else if let modes {
            if modes.isEmpty {
                sql += " AND 0"
            } else {
                sql += " AND mode IN (" + modes.map { _ in "?" }.joined(separator: ",") + ")"
                values += modes.map { .text($0) }
            }
        }
        return (sql, values)
    }

    public func totals(in range: DayRange, mode: String? = nil) throws -> Totals {
        let f = filter(range, mode: mode)
        return try db.query("SELECT \(Self.sums) FROM hourly WHERE \(f.sql)", f.values) {
            Self.totals($0, from: 0)
        }.first ?? .zero
    }

    public func totalsByMode(in range: DayRange) throws -> [String: Totals] {
        let f = filter(range, mode: nil)
        let rows = try db.query("SELECT mode, \(Self.sums) FROM hourly WHERE \(f.sql) GROUP BY mode", f.values) {
            ($0.text(0), Self.totals($0, from: 1))
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    /// `modes` limits the sums to the listed mode ids when no single `mode` is given.
    public func totalsByDay(in range: DayRange, mode: String? = nil, modes: [String]? = nil) throws -> [(day: String, totals: Totals)] {
        let f = filter(range, mode: mode, modes: modes)
        return try db.query("SELECT day, \(Self.sums) FROM hourly WHERE \(f.sql) GROUP BY day ORDER BY day", f.values) {
            (day: $0.text(0), totals: Self.totals($0, from: 1))
        }
    }

    /// Per day and mode, oldest day first.
    public func totalsByDayAndMode(in range: DayRange) throws -> [(day: String, modeID: String, totals: Totals)] {
        let f = filter(range, mode: nil, modes: nil)
        return try db.query("SELECT day, mode, \(Self.sums) FROM hourly WHERE \(f.sql) GROUP BY day, mode ORDER BY day, mode", f.values) {
            (day: $0.text(0), modeID: $0.text(1), totals: Self.totals($0, from: 2))
        }
    }

    /// `modes` limits the sums to the listed mode ids when no single `mode` is given.
    public func totalsByHour(in range: DayRange, mode: String? = nil, modes: [String]? = nil) throws -> [Int: Totals] {
        let f = filter(range, mode: mode, modes: modes)
        let rows = try db.query("SELECT hour, \(Self.sums) FROM hourly WHERE \(f.sql) GROUP BY hour", f.values) {
            ($0.int(0), Self.totals($0, from: 1))
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    /// Every stored hourly row in the range, oldest first. Used by export.
    public func hourlyRows(in range: DayRange) throws -> [(key: HourKey, totals: Totals)] {
        let columns = Self.sums.replacingOccurrences(of: "SUM(", with: "(")
        return try db.query("""
        SELECT day, hour, mode, \(columns) FROM hourly WHERE day BETWEEN ? AND ? ORDER BY day, hour, mode
        """, [.text(range.from), .text(range.to)]) {
            (key: HourKey(day: $0.text(0), hour: $0.int(1), modeID: $0.text(2)), totals: Self.totals($0, from: 3))
        }
    }

    /// Days in the range that have any typing recorded, in the listed modes if `modes` is given.
    public func daysWithData(in range: DayRange, modes: [String]? = nil) throws -> Int {
        let f = filter(range, mode: nil, modes: modes)
        return try db.query("SELECT COUNT(DISTINCT day) FROM hourly WHERE \(f.sql) AND chars > 0", f.values) {
            $0.int(0)
        }.first ?? 0
    }

    /// Per key and character, most pressed first.
    public func keyStats(in range: DayRange, mode: String? = nil) throws -> [KeyStatRow] {
        let f = filter(range, mode: mode)
        return try db.query("""
        SELECT key_code, char, SUM(presses), SUM(errors), SUM(cost_s) FROM key_stats WHERE \(f.sql)
        GROUP BY key_code, char ORDER BY SUM(presses) DESC
        """, f.values) {
            KeyStatRow(keyCode: UInt16($0.int(0)), char: $0.text(1),
                       stat: KeyStat(presses: $0.int(2), errors: $0.int(3), costSeconds: $0.double(4)))
        }
    }

    /// Per letter pair, costliest first.
    public func bigrams(in range: DayRange) throws -> [BigramRow] {
        try db.query("""
        SELECT bigram, SUM(count), SUM(errors), SUM(cost_s), SUM(interval_s) FROM bigram_stats
        WHERE day BETWEEN ? AND ? GROUP BY bigram ORDER BY SUM(cost_s) DESC, SUM(errors) DESC
        """, [.text(range.from), .text(range.to)]) {
            BigramRow(bigram: $0.text(0), stat: BigramStat(
                count: $0.int(1), errors: $0.int(2), costSeconds: $0.double(3), intervalSeconds: $0.double(4)
            ))
        }
    }

    /// `modes` keeps bursts of the listed mode ids when no single `mode` is given.
    public func bursts(in range: DayRange, mode: String? = nil, modes: [String]? = nil) throws -> [BurstRecord] {
        let f = filter(range, mode: mode, modes: modes)
        return try db.query("""
        SELECT start_ts, day, duration_s, mode, chars, deleted, words, clean_words, clean_chars, wrong_chars, wrong_words FROM bursts
        WHERE \(f.sql) ORDER BY start_ts
        """, f.values) {
            BurstRecord(
                start: Date(timeIntervalSince1970: $0.double(0)), day: $0.text(1), duration: $0.double(2),
                modeID: $0.text(3), chars: $0.int(4), deleted: $0.int(5), words: $0.int(6), cleanWords: $0.int(7),
                cleanChars: $0.int(8), wrongChars: $0.int(9), wrongWords: $0.int(10)
            )
        }
    }

    // MARK: - Blind time

    /// Adds time when Secure Event Input hid keystrokes to what is stored for that hour and holder.
    /// `holder` is the bundle identifier of the app holding Secure Input, or "unknown".
    public func addBlindTime(day: String, hour: Int, holder: String, seconds: Double) throws {
        try db.run("""
        INSERT INTO blind(day, hour, holder, seconds) VALUES(?,?,?,?)
        ON CONFLICT(day, hour, holder) DO UPDATE SET seconds = seconds + excluded.seconds
        """, [.text(day), .int(hour), .text(holder), .double(seconds)])
    }

    public func blindSeconds(in range: DayRange) throws -> Double {
        try db.query(
            "SELECT SUM(seconds) FROM blind WHERE day BETWEEN ? AND ?", [.text(range.from), .text(range.to)]
        ) { $0.double(0) }.first ?? 0
    }

    /// Blind time per holding app, longest first.
    public func blindByHolder(in range: DayRange) throws -> [(holder: String, seconds: Double)] {
        try db.query("""
        SELECT holder, SUM(seconds) FROM blind WHERE day BETWEEN ? AND ?
        GROUP BY holder ORDER BY SUM(seconds) DESC, holder
        """, [.text(range.from), .text(range.to)]) {
            (holder: $0.text(0), seconds: $0.double(1))
        }
    }

    // MARK: - Settings and agent state

    func value(_ key: String) throws -> Data? {
        try db.query("SELECT value FROM kv WHERE key = ?", [.text(key)]) { Data($0.text(0).utf8) }.first
    }

    func setValue<T: Encodable>(_ key: String, _ value: T) throws {
        let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try db.run(
            "INSERT INTO kv(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(key), .text(text)]
        )
    }

    public func loadSettings() throws -> UserSettings {
        guard let data = try value("settings") else { return UserSettings() }
        return try JSONDecoder().decode(UserSettings.self, from: data)
    }

    /// Reads, changes and writes settings in one transaction, so two processes cannot overwrite each other.
    @discardableResult
    public func updateSettings(_ change: (inout UserSettings) -> Void) throws -> UserSettings {
        try db.transaction {
            var settings = try loadSettings()
            change(&settings)
            try setValue("settings", settings)
            return settings
        }
    }

    public func loadAgentState() throws -> AgentState? {
        guard let data = try value("agent_state") else { return nil }
        return try JSONDecoder().decode(AgentState.self, from: data)
    }

    public func saveAgentState(_ state: AgentState) throws {
        try setValue("agent_state", state)
    }

    // MARK: - What we store

    private static let tables: [(table: String, title: String, explanation: String)] = [
        ("hourly", "Hourly totals",
         "For each hour and mode: active typing seconds, time at the keyboard, how many characters you typed and deleted, how many words were clean and how many characters they held, timing sums for rhythm, in coding and terminal apps how many long runs of arrow keys and of deletes there were, and how much of the typing happened while the microphone was in use (a call)."),
        ("key_stats", "Per-key counts",
         "For each day, mode and key: how often you pressed it, how often you had to correct a slip to get it, and the correction time that cost."),
        ("bigram_stats", "Letter-pair counts",
         "For each day and pair of letters typed in a row: how often, how often you had to correct a slip to get it, and timing."),
        ("bursts", "Typing bursts",
         "For each run of typing: when it started, how long it lasted, its mode, and character and word counts."),
        ("blind", "Blind time",
         "For each hour and app: seconds when that app's secure input (a password field, for example) hid your keys from Keystat. No keys are counted for that time."),
        ("editor_stats", "Editor activity",
         "From the editor extension, if you installed it. For each hour, editor and language: keys typed, characters inserted without typing, undo steps, and how many errors and warnings appeared or cleared. No code, file names or messages."),
        ("keyboard_stats", "Per keyboard and layout",
         "For each day, keyboard and keyboard layout: active typing seconds, characters typed and deleted, words, clean words and the characters in them, and lines. The keyboard is \"Built-in\", \"External\" or the product name an external keyboard reports; the layout is the one selected in macOS."),
        ("practice", "Practice drills",
         "For each day and letter pair you practised in Keystat's own window: lines finished, characters typed, characters that did not match the line, and seconds. The lines are dictionary words Keystat chose; what you typed is not kept."),
        ("synced_hourly", "Hourly totals from your other Macs",
         "Only if you set a sync folder. A copy of the hourly totals each of your other Macs wrote there, with that Mac's random id and the label you gave it. Turning sync off deletes these rows."),
    ]

    public func inventory() throws -> [TableInventory] {
        try Self.tables.map { entry in
            let row = try db.query("SELECT COUNT(*), MIN(day), MAX(day) FROM \(entry.table)") {
                ($0.int(0), $0.isNull(1) ? nil : $0.text(1), $0.isNull(2) ? nil : $0.text(2))
            }.first ?? (0, nil, nil)
            return TableInventory(
                table: entry.table, title: entry.title, explanation: entry.explanation,
                rows: row.0, firstDay: row.1, lastDay: row.2
            )
        }
    }

    /// The newest rows of an aggregate table, exactly as stored.
    public func sample(table: String, limit: Int = 20) throws -> TableSample {
        guard Self.tables.contains(where: { $0.table == table }) else {
            throw DatabaseError(message: "unknown table \(table)", code: -1)
        }
        let columns = try db.query("SELECT name FROM pragma_table_info('\(table)')") { $0.text(0) }
        let order = table == "bursts" ? "start_ts DESC" : (["blind", "editor_stats", "synced_hourly"].contains(table) ? "day DESC, hour DESC" : "day DESC")
        let rows = try db.query("SELECT * FROM \(table) ORDER BY \(order) LIMIT ?", [.int(limit)]) { row in
            columns.indices.map { row.text(Int32($0)) }
        }
        return TableSample(columns: columns, rows: rows)
    }

    // MARK: - Editor extension

    /// How far into a spool file the records have already been taken in.
    public func editorOffset(writer: String, file: Int) throws -> Int {
        try db.query("SELECT offset FROM editor_ingest WHERE writer = ? AND file = ?", [.text(writer), .int(file)]) {
            $0.int(0)
        }.first ?? 0
    }

    /// Adds editor records and moves the file's offset past them, in one transaction, so a record
    /// is never counted twice even if the app stops halfway through a file.
    public func ingest(_ records: [EditorRecord], writer: String, file: Int, offset: Int, calendar: Calendar = .current) throws {
        var clock = DayClock(calendar: calendar)
        try db.transaction {
            for r in records {
                let (day, hour) = clock.dayHour(r.time)
                try db.run("""
                INSERT INTO editor_stats(day, hour, editor, lang, typed, deleted, other, undo, composed,
                    err_up, err_down, warn_up, warn_down)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(day, hour, editor, lang) DO UPDATE SET
                    typed = typed + excluded.typed, deleted = deleted + excluded.deleted,
                    other = other + excluded.other, undo = undo + excluded.undo, composed = composed + excluded.composed,
                    err_up = err_up + excluded.err_up, err_down = err_down + excluded.err_down,
                    warn_up = warn_up + excluded.warn_up, warn_down = warn_down + excluded.warn_down
                """, [
                    .text(day), .int(hour), .text(r.editor), .text(r.language),
                    .int(r.typed), .int(r.deleted), .int(r.other), .int(r.undo), .int(r.composed),
                    .int(r.errorsAppeared), .int(r.errorsCleared), .int(r.warningsAppeared), .int(r.warningsCleared),
                ])
            }
            try db.run("""
            INSERT INTO editor_ingest(writer, file, offset) VALUES(?,?,?)
            ON CONFLICT(writer, file) DO UPDATE SET offset = excluded.offset
            """, [.text(writer), .int(file), .int(offset)])
        }
    }

    /// Per language, most typed first.
    public func editorStats(in range: DayRange) throws -> [EditorStat] {
        try db.query("""
        SELECT lang, SUM(typed), SUM(deleted), SUM(other), SUM(undo), SUM(composed),
            SUM(err_up), SUM(err_down), SUM(warn_up), SUM(warn_down)
        FROM editor_stats WHERE day BETWEEN ? AND ? GROUP BY lang ORDER BY SUM(typed) DESC, lang
        """, [.text(range.from), .text(range.to)]) { row in
            var stat = EditorStat(language: row.text(0))
            stat.typed = row.int(1)
            stat.deleted = row.int(2)
            stat.other = row.int(3)
            stat.undo = row.int(4)
            stat.composed = row.int(5)
            stat.errorsAppeared = row.int(6)
            stat.errorsCleared = row.int(7)
            stat.warningsAppeared = row.int(8)
            stat.warningsCleared = row.int(9)
            return stat
        }
    }

    /// Deletes every aggregate. Settings are kept. With `secure_delete` on, SQLite zeroes the freed pages.
    public func deleteAllData() throws {
        try db.transaction {
            for entry in Self.tables { try db.run("DELETE FROM \(entry.table)") }
        }
        try db.execute("VACUUM")
    }

    /// Size of the database files on disk, in bytes.
    public var sizeOnDisk: Int {
        ["", "-wal", "-shm"].reduce(0) { sum, suffix in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix)
            return sum + ((attributes?[.size] as? Int) ?? 0)
        }
    }
}
