import XCTest
import KeystatCore
@testable import KeystatStore

final class PracticeStoreTests: XCTestCase {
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

    private func makeStore() throws -> Store {
        try Store(url: directory.appendingPathComponent("test.sqlite"))
    }

    private func date(_ day: String) -> Date {
        DayClock(calendar: calendar).date(fromDay: day)!.addingTimeInterval(12 * 3600)
    }

    private func saveBigram(_ store: Store, day: String, _ bigram: String, count: Int, errors: Int, cost: Double = 1) throws {
        var d = PendingDeltas()
        d.bigrams[BigramKey(day: day, bigram: bigram)] = BigramStat(count: count, errors: errors, costSeconds: cost)
        try store.save(d)
    }

    func testPracticeAddsUpPerDayAndPair() throws {
        let store = try makeStore()
        try store.addPractice(day: "2026-12-08", pair: "th", PracticeStat(drills: 1, chars: 40, errors: 2, seconds: 12))
        try store.addPractice(day: "2026-12-08", pair: "th", PracticeStat(drills: 1, chars: 42, errors: 1, seconds: 10))
        try store.addPractice(day: "2026-12-09", pair: "th", PracticeStat(drills: 1, chars: 40, errors: 0, seconds: 9))
        try store.addPractice(day: "2026-12-09", pair: "er", PracticeStat(drills: 1, chars: 38, errors: 3, seconds: 11))

        let pairs = try store.practisedPairs()
        XCTAssertEqual(pairs.map(\.pair), ["er", "th"])
        XCTAssertEqual(pairs[1].firstDay, "2026-12-08")
        XCTAssertEqual(pairs[1].stat, PracticeStat(drills: 3, chars: 122, errors: 3, seconds: 31))
        XCTAssertEqual(try store.practiceTotals(in: DayRange(from: "2026-12-09", to: "2026-12-09")),
                       PracticeStat(drills: 2, chars: 78, errors: 3, seconds: 20))
        XCTAssertEqual(try store.practiceTotals(in: DayRange(from: "2026-01-01", to: "2026-01-02")), PracticeStat())
    }

    func testPracticeRefusesAnythingButALetterPair() throws {
        let store = try makeStore()
        for pair in ["the", "t", "", "t ", "TH", "é1"] {
            XCTAssertThrowsError(try store.addPractice(day: "2026-12-08", pair: pair, PracticeStat(drills: 1)), pair)
        }
        XCTAssertEqual(try store.practisedPairs().count, 0)
    }

    func testPracticeIsInTheInventorySampleAndDeleteAll() throws {
        let store = try makeStore()
        try store.addPractice(day: "2026-12-08", pair: "th", PracticeStat(drills: 1, chars: 40, errors: 2, seconds: 12))
        let entry = try XCTUnwrap(try store.inventory().first { $0.table == "practice" })
        XCTAssertEqual(entry.rows, 1)
        XCTAssertEqual(entry.firstDay, "2026-12-08")
        let sample = try store.sample(table: "practice")
        XCTAssertEqual(sample.columns, ["day", "pair", "drills", "chars", "errors", "seconds"])
        XCTAssertEqual(sample.rows, [["2026-12-08", "th", "1", "40", "2", "12.0"]])
        try store.deleteAllData()
        XCTAssertEqual(try store.practisedPairs().count, 0)
    }

    func testPairsToPractiseReadTheLastSevenDays() throws {
        let store = try makeStore()
        try saveBigram(store, day: "2026-12-10", "th", count: 30, errors: 3, cost: 5)
        try saveBigram(store, day: "2026-12-04", "er", count: 30, errors: 3, cost: 9)
        try saveBigram(store, day: "2026-12-03", "on", count: 30, errors: 3, cost: 20)   // eight days back
        try saveBigram(store, day: "2026-12-10", "an", count: 3, errors: 3, cost: 30)    // too few uses
        XCTAssertEqual(try store.pairsToPractise(now: date("2026-12-10"), calendar: calendar).map(\.bigram), ["er", "th"])
    }

    func testTransferComparesTheWeekBeforeWithTheDaysSince() throws {
        let store = try makeStore()
        // First practised on the 5th. Before: 28 Nov to 4 Dec. Since: 6 Dec onwards.
        try saveBigram(store, day: "2026-11-27", "th", count: 999, errors: 999)   // too early to count
        try saveBigram(store, day: "2026-11-28", "th", count: 60, errors: 6)
        try saveBigram(store, day: "2026-12-04", "th", count: 40, errors: 4)
        try saveBigram(store, day: "2026-12-05", "th", count: 500, errors: 500)   // the practice day itself is in neither
        try saveBigram(store, day: "2026-12-06", "th", count: 50, errors: 2)
        try saveBigram(store, day: "2026-12-10", "th", count: 50, errors: 1)
        try saveBigram(store, day: "2026-12-06", "er", count: 80, errors: 1)
        try store.addPractice(day: "2026-12-05", pair: "th", PracticeStat(drills: 2, chars: 80, errors: 4, seconds: 25))
        try store.addPractice(day: "2026-12-08", pair: "th", PracticeStat(drills: 1, chars: 40, errors: 0, seconds: 10))
        try store.addPractice(day: "2026-12-10", pair: "er", PracticeStat(drills: 1, chars: 40, errors: 0, seconds: 10))

        let rows = try store.practiceTransfer(now: date("2026-12-10"), calendar: calendar)
        XCTAssertEqual(rows.map(\.pair), ["er", "th"])
        let th = rows[1]
        XCTAssertEqual(th.firstPracticeDay, "2026-12-05")
        XCTAssertEqual(th.practice.drills, 3)
        XCTAssertEqual(th.before.count, 100)
        XCTAssertEqual(th.before.errors, 10)
        XCTAssertEqual(th.since.count, 100)
        XCTAssertEqual(th.since.errors, 3)
        XCTAssertEqual(th.reading, .lower)
        // "er" was first practised today: nothing since, so no comparison.
        XCTAssertEqual(rows[0].since.count, 0)
        XCTAssertEqual(rows[0].reading, .notEnoughUses)
    }
}
