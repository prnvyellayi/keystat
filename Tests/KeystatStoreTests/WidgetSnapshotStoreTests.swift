import XCTest
import KeystatCore
@testable import KeystatStore

final class WidgetSnapshotStoreTests: XCTestCase {
    private var directory: URL!
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// Thursday 10 December 2026, 15:30 UTC.
    private var now: Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15, minute: 30))! }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func save(_ store: Store, day: String, hour: Int, mode: String, active: Double, chars: Int = 0, deleted: Int = 0, cleanChars: Int = 0, lines: Int = 0) throws {
        var deltas = PendingDeltas()
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.cleanChars = cleanChars
        t.cleanWords = cleanChars / 5
        t.words = cleanChars / 5
        t.lines = lines
        deltas.hourly[HourKey(day: day, hour: hour, modeID: mode)] = t
        try store.save(deltas)
    }

    private func saveKey(_ store: Store, day: String, mode: String = "prose", code: UInt16, char: String, presses: Int, errors: Int) throws {
        var deltas = PendingDeltas()
        deltas.keys[KeyStatKey(day: day, modeID: mode, keyCode: code, char: char)] = KeyStat(presses: presses, errors: errors, costSeconds: 1)
        try store.save(deltas)
    }

    func testSnapshotIsBuiltFromWhatIsStored() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        try save(store, day: "2026-12-10", hour: 10, mode: "prose", active: 600, chars: 3000, deleted: 150, cleanChars: 2500)
        try save(store, day: "2026-12-10", hour: 10, mode: "coding", active: 300, chars: 1000, deleted: 100, lines: 15)
        try save(store, day: "2026-12-10", hour: 14, mode: "prose", active: 300, chars: 1500, deleted: 0, cleanChars: 1250)
        // Earlier days: one inside the four weeks, on a Thursday like today; one just outside them.
        try save(store, day: "2026-11-19", hour: 10, mode: "chat", active: 120, chars: 500, cleanChars: 400)
        try save(store, day: "2026-11-13", hour: 10, mode: "prose", active: 6000, chars: 500, cleanChars: 400)
        try save(store, day: "2026-11-12", hour: 10, mode: "prose", active: 6000, chars: 500, cleanChars: 400)
        try saveKey(store, day: "2026-12-10", code: 14, char: "e", presses: 200, errors: 10)
        try saveKey(store, day: "2026-12-01", mode: "coding", code: 14, char: "e", presses: 200, errors: 30)
        try saveKey(store, day: "2026-12-09", code: 35, char: "p", presses: 50, errors: 1)
        try saveKey(store, day: "2026-11-12", code: 12, char: "q", presses: 100, errors: 90)   // older than four weeks

        var settings = UserSettings()
        settings.dailyGoal = DailyGoal(kind: .activeMinutes, target: 30)
        let snapshot = try store.widgetSnapshot(settings: settings, now: now, calendar: utc)

        XCTAssertEqual(snapshot.day, "2026-12-10")
        XCTAssertEqual(snapshot.sentenceWPM, 50)                 // 3750 clean characters ÷ 5 over 15 minutes
        XCTAssertEqual(snapshot.codeLinesPerMinute, 3)           // 15 lines over 5 minutes
        XCTAssertEqual(snapshot.accuracy!, 1 - 250.0 / 5500, accuracy: 1e-4)
        XCTAssertEqual(snapshot.activeSeconds, 1200)
        XCTAssertEqual(snapshot.goal, WidgetSnapshot.Goal(kind: .activeMinutes, target: 30, progress: 20, streak: 0))
        XCTAssertEqual(snapshot.minutesByHour[10], 15)           // both modes in that hour
        XCTAssertEqual(snapshot.minutesByHour[14], 5)
        XCTAssertEqual(snapshot.modes.map(\.id), ["prose", "coding"])
        XCTAssertEqual(snapshot.modes.map(\.activeSeconds), [900, 300])
        // Thursday at 10: today's 15 minutes plus 2 from three weeks ago. Friday 13 November is the
        // first of the 28 days; Thursday 12 November is outside them.
        XCTAssertEqual(snapshot.grid[3][10], 17)
        XCTAssertEqual(snapshot.grid[3][14], 5)
        XCTAssertEqual(snapshot.grid[4][10], 100)
        XCTAssertEqual(snapshot.grid.joined().reduce(0, +), 122)
        // "e" over two days and two modes: 40 slips in 400 presses.
        XCTAssertEqual(snapshot.errorKeys, [
            WidgetSnapshot.ErrorKey(label: "e", presses: 400, errors: 40),
            WidgetSnapshot.ErrorKey(label: "p", presses: 50, errors: 1),
        ])
    }

    func testAnEmptyStoreGivesAnEmptySnapshotWithNoGoal() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        let snapshot = try store.widgetSnapshot(settings: UserSettings(), now: now, calendar: utc)
        XCTAssertFalse(snapshot.hasTypingToday)
        XCTAssertFalse(snapshot.hasPatterns)
        XCTAssertNil(snapshot.goal)
        XCTAssertNotNil(WidgetSnapshot.decode(try snapshot.encoded()))
    }

    func testAModeThatNoLongerExistsIsStillShown() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        try save(store, day: "2026-12-10", hour: 9, mode: "writing-club", active: 120, chars: 500, cleanChars: 400)
        let snapshot = try store.widgetSnapshot(settings: UserSettings(), now: now, calendar: utc)
        XCTAssertEqual(snapshot.modes.map(\.name), ["Writing-Club"])
        XCTAssertEqual(snapshot.modes.first?.rule, .dictionary)
        XCTAssertEqual(snapshot.sentenceWPM, 40)
    }

    func testFileIsWrittenWholeOwnerOnlyAndReadBack() throws {
        let url = directory.appendingPathComponent("nested/widget.json")
        var snapshot = WidgetSnapshot(generatedAt: now, day: "2026-12-10")
        snapshot.activeSeconds = 90
        try WidgetSnapshotFile.write(snapshot, to: url)
        XCTAssertEqual(WidgetSnapshotFile.read(from: url), snapshot)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)

        snapshot.activeSeconds = 180
        try WidgetSnapshotFile.write(snapshot, to: url)
        XCTAssertEqual(WidgetSnapshotFile.read(from: url)?.activeSeconds, 180)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), ["widget.json"],
                       "no temporary file is left behind")
    }

    func testReadGivesNothingForAMissingOrBrokenFile() throws {
        XCTAssertNil(WidgetSnapshotFile.read(from: directory.appendingPathComponent("absent.json")))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("widget.json")
        try Data("{\"version\":1}".utf8).write(to: url)
        XCTAssertNil(WidgetSnapshotFile.read(from: url))
    }

    func testTheInstalledLocationIsBesideTheDatabase() {
        // The widget extension is given read access to exactly this path, relative to the home folder.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(
            Store.dataDirectory.appendingPathComponent(WidgetSnapshot.fileName).path,
            home + "/" + WidgetSnapshot.defaultHomeRelativePath
        )
        XCTAssertEqual(WidgetSnapshotFile.defaultURL.lastPathComponent, "widget.json")
        XCTAssertEqual(WidgetSnapshotFile.defaultURL.deletingLastPathComponent().path, Store.defaultURL.deletingLastPathComponent().path)
    }
}
