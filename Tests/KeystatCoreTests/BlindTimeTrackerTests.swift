import XCTest
@testable import KeystatCore

final class BlindTimeTrackerTests: XCTestCase {
    private typealias Key = BlindTimeTracker.Key

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2026-12-08 10:00:00 UTC.
    private var start: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 10))! }

    /// Polls at `seconds` after the start, on both clocks.
    private func poll(_ tracker: inout BlindTimeTracker, at seconds: Double, blind: Bool, holder: String? = nil) {
        tracker.poll(now: 500 + seconds, wall: start + seconds, blind: blind, holder: holder)
    }

    func testCountsOnlyIntervalsBlindAtBothEnds() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 0, blind: false)
        poll(&tracker, at: 2, blind: true, holder: "com.apple.Terminal")    // previous poll was not blind
        poll(&tracker, at: 4, blind: true, holder: "com.apple.Terminal")    // 2 s
        poll(&tracker, at: 6, blind: true, holder: "com.apple.Terminal")    // 2 s
        poll(&tracker, at: 8, blind: false)                                 // current poll is not blind
        poll(&tracker, at: 10, blind: true, holder: "com.apple.Terminal")   // previous poll was not blind
        XCTAssertEqual(tracker.drain(), [Key(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal"): 4])
    }

    func testTheFirstPollAddsNothing() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 0, blind: true, holder: "com.example.app")
        XCTAssertTrue(tracker.drain().isEmpty)
    }

    func testIgnoresIntervalsOverTenSeconds() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 0, blind: true, holder: "a.b")
        poll(&tracker, at: 10, blind: true, holder: "a.b")      // exactly 10 s still counts
        poll(&tracker, at: 20.5, blind: true, holder: "a.b")    // the Mac slept: dropped
        poll(&tracker, at: 22.5, blind: true, holder: "a.b")    // counting resumes from the poll after
        XCTAssertEqual(tracker.drain(), [Key(day: "2026-12-08", hour: 10, holder: "a.b"): 12])
    }

    func testIgnoresAClockThatDoesNotAdvance() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 5, blind: true, holder: "a.b")
        poll(&tracker, at: 5, blind: true, holder: "a.b")
        poll(&tracker, at: 3, blind: true, holder: "a.b")
        XCTAssertTrue(tracker.drain().isEmpty)
    }

    func testSplitsByHolderAndNamesAMissingOneUnknown() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 0, blind: true, holder: "com.apple.Terminal")
        poll(&tracker, at: 2, blind: true, holder: "com.apple.Terminal")
        poll(&tracker, at: 4, blind: true, holder: "com.apple.loginwindow")  // goes to the holder seen now
        poll(&tracker, at: 6, blind: true, holder: nil)
        poll(&tracker, at: 9, blind: true, holder: "")
        XCTAssertEqual(tracker.drain(), [
            Key(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal"): 2,
            Key(day: "2026-12-08", hour: 10, holder: "com.apple.loginwindow"): 2,
            Key(day: "2026-12-08", hour: 10, holder: "unknown"): 5,
        ])
    }

    func testBucketsByTheHourAndDayOfTheLaterPoll() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 3598, blind: true, holder: "a.b")                 // 10:59:58
        poll(&tracker, at: 3601, blind: true, holder: "a.b")                 // 11:00:01
        poll(&tracker, at: 14 * 3600 - 1, blind: true, holder: "a.b")        // 23:59:59, after a long gap
        poll(&tracker, at: 14 * 3600 + 1, blind: true, holder: "a.b")        // 00:00:01 the next day
        XCTAssertEqual(tracker.drain(), [
            Key(day: "2026-12-08", hour: 11, holder: "a.b"): 3,
            Key(day: "2026-12-09", hour: 0, holder: "a.b"): 2,
        ])
    }

    func testDrainEmptiesButKeepsAccruing() {
        var tracker = BlindTimeTracker(calendar: calendar)
        poll(&tracker, at: 0, blind: true, holder: "a.b")
        poll(&tracker, at: 2, blind: true, holder: "a.b")
        XCTAssertEqual(tracker.drain().values.reduce(0, +), 2)
        XCTAssertTrue(tracker.drain().isEmpty)
        poll(&tracker, at: 4, blind: true, holder: "a.b")
        XCTAssertEqual(tracker.drain().values.reduce(0, +), 2, "the interval across the drain is not lost")
    }
}
