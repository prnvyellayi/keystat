import XCTest
import KeystatCore
@testable import KeystatStore

final class ShareCardTests: XCTestCase {
    private var directory: URL!
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func save(_ store: Store, day: String, mode: String, active: Double, chars: Int, deleted: Int, cleanChars: Int, lines: Int = 0) throws {
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.cleanChars = cleanChars
        t.words = cleanChars / 5      // net speed is correct words per minute
        t.cleanWords = cleanChars / 5
        t.lines = lines
        d.hourly[HourKey(day: day, hour: 10, modeID: mode)] = t
        // Data the card must never show.
        d.bigrams[BigramKey(day: day, bigram: "zq")] = BigramStat(count: 9, errors: 3, costSeconds: 40)
        d.keys[KeyStatKey(day: day, modeID: mode, keyCode: 0, char: "a")] = KeyStat(presses: 9, errors: 3)
        try store.save(d)
    }

    func testCardCoversTheLastCompleteWeekAndFoldsCustomModes() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        var settings = UserSettings()
        settings.rules.addCustomMode(name: "Acme Corp bid", wordRule: .dictionary)
        settings.rules.addCustomMode(name: "Secret", wordRule: .dictionary)
        // Thursday 10 December 2026: the last complete week is 30 November to 6 December.
        let now = DayClock(calendar: calendar).date(fromDay: "2026-12-10")!
        try save(store, day: "2026-12-01", mode: "prose", active: 600, chars: 3000, deleted: 150, cleanChars: 2500)
        try save(store, day: "2026-12-02", mode: "coding", active: 300, chars: 900, deleted: 30, cleanChars: 600, lines: 40)
        try save(store, day: "2026-12-03", mode: "acme-corp-bid", active: 60, chars: 300, deleted: 0, cleanChars: 250)
        try save(store, day: "2026-12-03", mode: "secret", active: 40, chars: 200, deleted: 0, cleanChars: 150)
        try save(store, day: "2026-12-08", mode: "chat", active: 999, chars: 999, deleted: 0, cleanChars: 900)   // this week: not on the card

        let card = try store.shareCard(settings: settings, now: now, calendar: calendar)
        XCTAssertEqual(card.week, DayRange(from: "2026-11-30", to: "2026-12-06"))
        XCTAssertTrue(card.hasData)
        XCTAssertEqual(card.activeSeconds, 1000)
        XCTAssertEqual(card.sentenceNetWPM!, (2900.0 / 5) / (700.0 / 60), accuracy: 1e-9)
        XCTAssertEqual(card.codeLinesPerMinute!, 8, accuracy: 1e-9)
        XCTAssertEqual(card.accuracy!, 1 - 180.0 / 4400, accuracy: 1e-9)
        XCTAssertEqual(card.modes.map(\.id), ["prose", "coding", "custom"])
        XCTAssertEqual(card.modes.map(\.name), ["Prose", "Coding", "Custom"])
        XCTAssertEqual(card.modes[2].activeSeconds, 100)
        XCTAssertEqual(card.modes.reduce(0) { $0 + card.fraction($1) }, 1, accuracy: 1e-9)

        // Nothing the card holds mentions a custom mode's name, a letter pair or a key.
        let dump = String(describing: card)
        for hidden in ["Acme", "Secret", "acme", "secret", "zq"] {
            XCTAssertFalse(dump.contains(hidden), hidden)
        }
    }

    func testCardForAnEmptyWeekHasNoData() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        let card = try store.shareCard(settings: UserSettings(), now: DayClock(calendar: calendar).date(fromDay: "2026-12-10")!, calendar: calendar)
        XCTAssertFalse(card.hasData)
        XCTAssertTrue(card.modes.isEmpty)
        XCTAssertNil(card.sentenceNetWPM)
        XCTAssertNil(card.codeLinesPerMinute)
    }
}
