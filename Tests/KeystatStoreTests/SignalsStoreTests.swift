import XCTest
import KeystatCore
@testable import KeystatStore

final class SignalsStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() throws -> Store {
        try Store(url: directory.appendingPathComponent("test.sqlite"))
    }

    private let us = InputLayout(id: "com.apple.keylayout.US", name: "U.S.")
    private let dvorak = InputLayout(id: "com.apple.keylayout.Dvorak", name: "Dvorak")

    private func board(active: Double, chars: Int, deleted: Int, cleanChars: Int) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = chars / 5
        t.cleanWords = cleanChars / 5
        t.cleanChars = cleanChars
        t.lines = 2
        return t
    }

    func testKeyboardStatsAddUpPerKeyboardAndLayout() throws {
        let store = try makeStore()
        var first = PendingDeltas()
        first.keyboards[KeyboardStatKey(day: "2026-12-07", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 300, deleted: 30, cleanChars: 250)
        first.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 300, deleted: 0, cleanChars: 250)
        first.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Example K2", layout: dvorak)] = board(active: 240, chars: 400, deleted: 40, cleanChars: 300)
        try store.save(first)
        var second = PendingDeltas()
        second.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 300, deleted: 0, cleanChars: 250)
        try store.save(second)

        let rows = try store.keyboardStats(in: DayRange(from: "2026-12-07", to: "2026-12-08"))
        XCTAssertEqual(rows.map(\.keyboard), ["Example K2", "Built-in"], "longest active time first")
        XCTAssertEqual(rows[0].layout, "com.apple.keylayout.Dvorak")
        XCTAssertEqual(rows[0].layoutName, "Dvorak")
        XCTAssertEqual(rows[0].totals.netWPM!, 20, accuracy: 1e-9, "80 words over 4 minutes")
        XCTAssertEqual(rows[0].totals.accuracy!, 0.9, accuracy: 1e-9)
        XCTAssertEqual(rows[1].totals.activeSeconds, 180)
        XCTAssertEqual(rows[1].totals.chars, 900)
        XCTAssertEqual(rows[1].totals.deleted, 30)
        XCTAssertEqual(rows[1].totals.cleanChars, 750)
        XCTAssertEqual(rows[1].totals.lines, 6)
        XCTAssertEqual(rows[1].totals.netWPM!, 60, accuracy: 1e-9, "180 words over 3 minutes")

        let oneDay = try store.keyboardStats(in: DayRange(from: "2026-12-07", to: "2026-12-07"))
        XCTAssertEqual(oneDay.map(\.keyboard), ["Built-in"])
    }

    func testALayoutKeepsItsLatestName() throws {
        let store = try makeStore()
        var old = PendingDeltas()
        old.keyboards[KeyboardStatKey(day: "2026-12-07", keyboard: "Built-in", layout: InputLayout(id: "com.apple.keylayout.US", name: "US"))] = board(active: 60, chars: 10, deleted: 0, cleanChars: 5)
        try store.save(old)
        var new = PendingDeltas()
        new.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 10, deleted: 0, cleanChars: 5)
        try store.save(new)
        let rows = try store.keyboardStats(in: DayRange(from: "2026-12-01", to: "2026-12-31"))
        XCTAssertEqual(rows.count, 1, "one layout, whatever it was called on the day")
        XCTAssertEqual(rows[0].layoutName, "U.S.")
        XCTAssertEqual(rows[0].totals.chars, 20)
    }

    func testKeyboardStatsAreSampledAndDeletedWithEverythingElse() throws {
        let store = try makeStore()
        var d = PendingDeltas()
        d.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 300, deleted: 30, cleanChars: 250)
        try store.save(d)
        let entry = try XCTUnwrap(try store.inventory().first { $0.table == "keyboard_stats" })
        XCTAssertEqual(entry.rows, 1)
        XCTAssertEqual(entry.firstDay, "2026-12-08")
        XCTAssertFalse(entry.explanation.isEmpty)
        let sample = try store.sample(table: "keyboard_stats")
        XCTAssertEqual(sample.columns, ["day", "keyboard", "layout", "layout_name", "active_s", "chars", "deleted", "words", "clean_words", "clean_chars", "lines"])
        XCTAssertEqual(sample.rows.first?.prefix(4).map { $0 }, ["2026-12-08", "Built-in", "com.apple.keylayout.US", "U.S."])
        try store.deleteAllData()
        XCTAssertTrue(try store.keyboardStats(in: DayRange(from: "2026-12-08", to: "2026-12-08")).isEmpty)
    }

    func testTheBuiltInKeyboardTypeIsRemembered() throws {
        let store = try makeStore()
        XCTAssertNil(try store.builtInKeyboardType())
        try store.setBuiltInKeyboardType(91)
        XCTAssertEqual(try Store(url: store.url).builtInKeyboardType(), 91)
        try store.deleteAllData()
        XCTAssertEqual(try store.builtInKeyboardType(), 91, "not typing data; kept with the settings")
    }

    func testRunCountsAreSavedAndSummed() throws {
        let store = try makeStore()
        var d = PendingDeltas()
        var t = Totals()
        t.navKeys = 20
        t.arrowRuns = 2
        t.arrowRunKeys = 15
        t.deleteRuns = 1
        t.deleteRunKeys = 7
        d.hourly[HourKey(day: "2026-12-08", hour: 10, modeID: "coding")] = t
        d.hourly[HourKey(day: "2026-12-08", hour: 11, modeID: "terminal")] = t
        try store.save(d)
        try store.save(d)
        let day = DayRange(from: "2026-12-08", to: "2026-12-08")
        let totals = try store.totals(in: day)
        XCTAssertEqual(totals.arrowRuns, 8)
        XCTAssertEqual(totals.arrowRunKeys, 60)
        XCTAssertEqual(totals.deleteRuns, 4)
        XCTAssertEqual(totals.deleteRunKeys, 28)
        XCTAssertEqual(try store.totals(in: day, mode: "coding").arrowRuns, 4)
        XCTAssertEqual(try store.hourlyRows(in: day).first?.totals.deleteRunKeys, 14)
    }

    func testCallTimeIsSavedAndSummed() throws {
        let store = try makeStore()
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = 100
        t.chars = 400
        t.callSeconds = 40.5
        t.callChars = 150
        d.hourly[HourKey(day: "2026-12-08", hour: 10, modeID: "chat")] = t
        try store.save(d)
        try store.save(d)
        let totals = try store.totals(in: DayRange(from: "2026-12-08", to: "2026-12-08"))
        XCTAssertEqual(totals.callSeconds, 81)
        XCTAssertEqual(totals.callChars, 300)
        XCTAssertEqual(totals.chars, 800)
        XCTAssertEqual(try store.totalsByMode(in: DayRange(from: "2026-12-08", to: "2026-12-08"))["chat"]?.callChars, 300)
    }

    /// A database at the schema before keyboards, run counts and call time: the columns and the
    /// table are added and the rows keep their values.
    func testVersionThreeDatabaseGainsTheNewColumnsAndTable() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("v3.sqlite")
        do {
            let old = try Database(path: url.path)
            try old.execute("""
            CREATE TABLE hourly(
                day TEXT NOT NULL, hour INTEGER NOT NULL, mode TEXT NOT NULL,
                active_s REAL NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
                words INTEGER NOT NULL DEFAULT 0, clean_words INTEGER NOT NULL DEFAULT 0,
                nav_keys INTEGER NOT NULL DEFAULT 0, shortcut_keys INTEGER NOT NULL DEFAULT 0,
                nav_s REAL NOT NULL DEFAULT 0, correction_s REAL NOT NULL DEFAULT 0,
                iki_n INTEGER NOT NULL DEFAULT 0, iki_sum REAL NOT NULL DEFAULT 0, iki_sumsq REAL NOT NULL DEFAULT 0,
                clean_chars INTEGER NOT NULL DEFAULT 0, session_s REAL NOT NULL DEFAULT 0,
                lines INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(day, hour, mode)) WITHOUT ROWID;
            INSERT INTO hourly(day, hour, mode, active_s, chars, lines) VALUES('2026-12-01', 9, 'coding', 120, 500, 7);
            PRAGMA user_version = 3;
            """)
        }
        let store = try Store(url: url)
        let range = DayRange(from: "2026-12-01", to: "2026-12-08")
        let before = try store.totals(in: range)
        XCTAssertEqual(before.chars, 500)
        XCTAssertEqual(before.lines, 7)
        XCTAssertEqual(before.arrowRuns, 0)
        XCTAssertEqual(before.callSeconds, 0)
        XCTAssertTrue(try store.keyboardStats(in: range).isEmpty)

        var d = PendingDeltas()
        var t = Totals()
        t.chars = 10
        t.arrowRuns = 1
        t.arrowRunKeys = 6
        t.callSeconds = 3
        t.callChars = 10
        d.hourly[HourKey(day: "2026-12-01", hour: 9, modeID: "coding")] = t
        d.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)] = board(active: 60, chars: 10, deleted: 0, cleanChars: 5)
        try store.save(d)
        let after = try store.totals(in: range)
        XCTAssertEqual(after.chars, 510)
        XCTAssertEqual(after.arrowRunKeys, 6)
        XCTAssertEqual(after.callChars, 10)
        XCTAssertEqual(try store.keyboardStats(in: range).count, 1)
        XCTAssertEqual(try Database(path: url.path).query("PRAGMA user_version") { $0.int(0) }.first, Store.schemaVersion)
    }

    func testTheNotifiedWeekIsRememberedAndOutlivesADataWipe() throws {
        let store = try makeStore()
        XCTAssertNil(try store.weeklyReportNotifiedWeek())
        try store.setWeeklyReportNotifiedWeek("2026-12-07")
        XCTAssertEqual(try Store(url: store.url).weeklyReportNotifiedWeek(), "2026-12-07")
        try store.setWeeklyReportNotifiedWeek("2026-12-14")
        try store.deleteAllData()
        XCTAssertEqual(try store.weeklyReportNotifiedWeek(), "2026-12-14")
    }
}
