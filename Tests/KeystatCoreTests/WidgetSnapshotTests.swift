import XCTest
@testable import KeystatCore

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func totals(active: Double = 0, chars: Int = 0, deleted: Int = 0, cleanChars: Int = 0, lines: Int = 0) -> Totals {
    var t = Totals()
    t.activeSeconds = active
    t.chars = chars
    t.deleted = deleted
    t.cleanChars = cleanChars
    t.words = cleanChars / 5      // net speed is correct words per minute
    t.lines = lines
    return t
}

final class WidgetSnapshotTests: XCTestCase {
    /// Thursday 10 December 2026, 15:30 UTC.
    private let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15, minute: 30))!

    private func build(
        byMode: [(mode: Mode, totals: Totals)] = [], byHour: [Int: Totals] = [:], goal: GoalStatus? = nil,
        hours: [WidgetSnapshot.HourCell] = [], keys: [(char: String, stat: KeyStat)] = []
    ) -> WidgetSnapshot {
        WidgetSnapshot.build(now: now, calendar: utc, todayByMode: byMode, todayByHour: byHour, goal: goal, recentHours: hours, recentKeys: keys)
    }

    func testTodayFiguresSplitSentencesFromCode() {
        let snapshot = build(byMode: [
            (mode: .prose, totals: totals(active: 600, chars: 3000, deleted: 150, cleanChars: 2500)),
            (mode: .chat, totals: totals(active: 300, chars: 1000, deleted: 50, cleanChars: 1000)),
            (mode: .coding, totals: totals(active: 300, chars: 1000, deleted: 200, lines: 20)),
        ])
        XCTAssertEqual(snapshot.day, "2026-12-10")
        XCTAssertEqual(snapshot.generatedAt, now)
        // 3500 clean characters ÷ 5 over 15 minutes of sentences; the code's minutes do not dilute it.
        XCTAssertEqual(snapshot.sentenceWPM!, 700.0 / 15, accuracy: 0.05)
        // 20 lines over the 5 minutes of code.
        XCTAssertEqual(snapshot.codeLinesPerMinute, 4)
        // 400 deleted of 5000 typed, all modes.
        XCTAssertEqual(snapshot.accuracy, 0.92)
        XCTAssertEqual(snapshot.activeSeconds, 1200)
        XCTAssertTrue(snapshot.hasTypingToday)
    }

    func testAnEmptyDayHasNoSpeedsAndNoModes() {
        let snapshot = build()
        XCTAssertNil(snapshot.sentenceWPM)
        XCTAssertNil(snapshot.codeLinesPerMinute)
        XCTAssertNil(snapshot.accuracy)
        XCTAssertEqual(snapshot.activeSeconds, 0)
        XCTAssertFalse(snapshot.hasTypingToday)
        XCTAssertFalse(snapshot.hasPatterns)
        XCTAssertEqual(snapshot.minutesByHour, Array(repeating: 0, count: 24))
        XCTAssertTrue(snapshot.modes.isEmpty)
        XCTAssertTrue(snapshot.errorKeys.isEmpty)
        XCTAssertNil(snapshot.goal)
    }

    func testModesAreLongestFirstWithTheSpeedThatSuitsEach() {
        let snapshot = build(byMode: [
            (mode: .coding, totals: totals(active: 120, chars: 400, cleanChars: 300, lines: 6)),
            (mode: .prose, totals: totals(active: 600, chars: 3000, cleanChars: 2500)),
            (mode: .browser, totals: totals(active: 0.4, chars: 2)),
        ])
        XCTAssertEqual(snapshot.modes.map(\.id), ["prose", "coding"], "under a second of typing is left out")
        XCTAssertEqual(snapshot.modes[0].netWPM, 50)
        XCTAssertNil(snapshot.modes[0].linesPerMinute)
        XCTAssertEqual(snapshot.modes[1].linesPerMinute, 3)
        XCTAssertNil(snapshot.modes[1].netWPM, "code is not scored in words")
        XCTAssertEqual(snapshot.modes[1].name, "Coding")
    }

    func testMinutesByHourCoversTheDayAndIgnoresHoursThatCannotBe() {
        let snapshot = build(byHour: [9: totals(active: 90), 23: totals(active: 600), 24: totals(active: 600), -1: totals(active: 600)])
        XCTAssertEqual(snapshot.minutesByHour.count, 24)
        XCTAssertEqual(snapshot.minutesByHour[9], 1.5)
        XCTAssertEqual(snapshot.minutesByHour[23], 10)
        XCTAssertEqual(snapshot.minutesByHour.reduce(0, +), 11.5)
    }

    func testGoalCarriesProgressAndStreak() {
        let status = GoalStatus(goal: DailyGoal(kind: .activeMinutes, target: 60), progress: 34, streak: 5)
        let goal = build(goal: status).goal
        XCTAssertEqual(goal, WidgetSnapshot.Goal(kind: .activeMinutes, target: 60, progress: 34, streak: 5))
        XCTAssertEqual(goal!.fraction, 34.0 / 60, accuracy: 1e-9)
        XCTAssertFalse(goal!.isMet)
        XCTAssertEqual(WidgetSnapshot.Goal(kind: .words, target: 100, progress: 250, streak: 0).fraction, 1)
    }

    func testGridAddsUpByWeekdayMondayFirst() {
        let snapshot = build(hours: [
            .init(day: "2026-12-10", hour: 15, activeSeconds: 600),   // Thursday
            .init(day: "2026-12-03", hour: 15, activeSeconds: 300),   // the Thursday before
            .init(day: "2026-12-07", hour: 9, activeSeconds: 120),    // Monday
            .init(day: "2026-12-06", hour: 23, activeSeconds: 60),    // Sunday
            .init(day: "2026-12-06", hour: 24, activeSeconds: 60),    // not an hour
            .init(day: "nonsense", hour: 3, activeSeconds: 60),       // not a day
        ])
        XCTAssertEqual(snapshot.grid.count, 7)
        XCTAssertTrue(snapshot.grid.allSatisfy { $0.count == 24 })
        XCTAssertEqual(snapshot.grid[3][15], 15)
        XCTAssertEqual(snapshot.grid[0][9], 2)
        XCTAssertEqual(snapshot.grid[6][23], 1)
        XCTAssertEqual(snapshot.grid.joined().reduce(0, +), 18)
        XCTAssertTrue(snapshot.hasPatterns)
    }

    func testErrorKeysAreTheThreeWorstRatesAmongKeysPressedEnough() {
        let snapshot = build(keys: [
            (char: "e", stat: KeyStat(presses: 1000, errors: 20)),     // 2%
            (char: "p", stat: KeyStat(presses: 100, errors: 9)),       // 9%
            (char: ";", stat: KeyStat(presses: 40, errors: 6)),        // 15%
            (char: "q", stat: KeyStat(presses: 19, errors: 19)),       // too few presses to rank
            (char: "t", stat: KeyStat(presses: 500, errors: 0)),       // never wrong
            (char: " ", stat: KeyStat(presses: 300, errors: 12)),      // 4%
            // The same character from two physical keys is one key to the person.
            (char: "1", stat: KeyStat(presses: 15, errors: 2)),
            (char: "1", stat: KeyStat(presses: 15, errors: 1)),        // together 30 presses, 10%
        ])
        XCTAssertEqual(snapshot.errorKeys.map(\.label), [";", "1", "p"])
        XCTAssertEqual(snapshot.errorKeys[0].errorRate, 0.15, accuracy: 1e-9)
        XCTAssertEqual(snapshot.errorKeys[1], WidgetSnapshot.ErrorKey(label: "1", presses: 30, errors: 3))
        XCTAssertEqual(build(keys: [(char: " ", stat: KeyStat(presses: 300, errors: 12))]).errorKeys.map(\.label), ["Space"])
    }

    func testShownOnALaterDayClearsTodayButKeepsThePatterns() {
        var snapshot = build(
            byMode: [(mode: .prose, totals: totals(active: 600, chars: 3000, deleted: 150, cleanChars: 2500))],
            byHour: [10: totals(active: 600)],
            goal: GoalStatus(goal: DailyGoal(kind: .activeMinutes, target: 30), progress: 10, streak: 4),
            hours: [.init(day: "2026-12-10", hour: 10, activeSeconds: 600)],
            keys: [(char: "e", stat: KeyStat(presses: 100, errors: 5))]
        )
        XCTAssertEqual(snapshot.shown(on: "2026-12-10"), snapshot, "on its own day it is shown as written")

        let next = snapshot.shown(on: "2026-12-11")
        XCTAssertEqual(next.day, "2026-12-11")
        XCTAssertNil(next.sentenceWPM)
        XCTAssertNil(next.accuracy)
        XCTAssertEqual(next.activeSeconds, 0)
        XCTAssertEqual(next.minutesByHour.reduce(0, +), 0)
        XCTAssertTrue(next.modes.isEmpty)
        XCTAssertEqual(next.goal, WidgetSnapshot.Goal(kind: .activeMinutes, target: 30, progress: 0, streak: 4))
        XCTAssertEqual(next.grid, snapshot.grid)
        XCTAssertEqual(next.errorKeys, snapshot.errorKeys)
        snapshot.goal = nil
        XCTAssertNil(snapshot.shown(on: "2026-12-11").goal)
    }

    func testFileRoundTrip() throws {
        let snapshot = build(
            byMode: [
                (mode: .prose, totals: totals(active: 613.37, chars: 3001, deleted: 149, cleanChars: 2503)),
                (mode: .coding, totals: totals(active: 77.7, chars: 400, lines: 7)),
            ],
            byHour: [10: totals(active: 613.37), 11: totals(active: 77.7)],
            goal: GoalStatus(goal: DailyGoal(kind: .words, target: 1500), progress: 900, streak: 2),
            hours: [.init(day: "2026-12-10", hour: 10, activeSeconds: 613.37)],
            keys: [(char: "e", stat: KeyStat(presses: 100, errors: 5))]
        )
        let data = try snapshot.encoded()
        XCTAssertEqual(WidgetSnapshot.decode(data), snapshot)
        XCTAssertLessThan(data.count, 4096, "the widget reads this on every refresh; it should stay small")
    }

    func testTheFileHoldsOnlyTheFieldsOfTheSnapshot() throws {
        let snapshot = build(byMode: [(mode: .prose, totals: totals(active: 600, chars: 3000, cleanChars: 2500))],
                             goal: GoalStatus(goal: DailyGoal(kind: .words, target: 1500), progress: 900, streak: 2))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: snapshot.encoded()) as? [String: Any])
        XCTAssertEqual(Set(object.keys), [
            "version", "generatedAt", "day", "sentenceWPM", "accuracy", "activeSeconds", "goal",
            "minutesByHour", "modes", "grid", "errorKeys",
        ])
        XCTAssertEqual(object["generatedAt"] as? Double, now.timeIntervalSince1970)
    }

    func testDecodeRefusesWhatIsNotASnapshotOfThisVersion() throws {
        let good = build(byMode: [(mode: .prose, totals: totals(active: 600, chars: 3000, cleanChars: 2500))])
        func mutated(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: good.encoded()) as? [String: Any])
            change(&object)
            return try JSONSerialization.data(withJSONObject: object)
        }
        XCTAssertNotNil(WidgetSnapshot.decode(try mutated { _ in }))
        XCTAssertNil(WidgetSnapshot.decode(Data()))
        XCTAssertNil(WidgetSnapshot.decode(Data("not json".utf8)))
        XCTAssertNil(WidgetSnapshot.decode(Data("{}".utf8)))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["version"] = WidgetSnapshot.currentVersion + 1 }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["minutesByHour"] = [1.0, 2.0] }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["grid"] = Array(repeating: Array(repeating: 0.0, count: 24), count: 6) }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["grid"] = Array(repeating: Array(repeating: 0.0, count: 23), count: 7) }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["activeSeconds"] = -5.0 }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["sentenceWPM"] = -1.0 }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["day"] = "today" }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["errorKeys"] = [["label": "e", "presses": 5, "errors": 9]] }))
        XCTAssertNil(WidgetSnapshot.decode(try mutated { $0["goal"] = ["kind": "words", "target": 0, "progress": 1, "streak": 0] }))
        XCTAssertNil(WidgetSnapshot.decode(Data(count: 300 * 1024)))
    }
}

final class WidgetSnapshotScheduleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheFirstCheckWritesAndThenNothingIsDueUntilSomethingChanges() {
        var schedule = WidgetSnapshotSchedule()
        XCTAssertTrue(schedule.isDue(now: start, day: "2026-12-10"))
        schedule.attempted(now: start, day: "2026-12-10", succeeded: true)
        XCTAssertFalse(schedule.isDue(now: start + 5, day: "2026-12-10"))
        XCTAssertFalse(schedule.isDue(now: start + 3600, day: "2026-12-10"), "nothing changed, so nothing to write")
    }

    func testASaveIsWrittenAtMostOnceAMinuteAndIsNotLost() {
        var schedule = WidgetSnapshotSchedule()
        schedule.attempted(now: start, day: "2026-12-10", succeeded: true)
        schedule.markDirty()
        XCTAssertFalse(schedule.isDue(now: start + 30, day: "2026-12-10"))
        XCTAssertFalse(schedule.isDue(now: start + 59.9, day: "2026-12-10"))
        XCTAssertTrue(schedule.isDue(now: start + 60, day: "2026-12-10"), "the held-back write happens once the minute is up")
        schedule.attempted(now: start + 60, day: "2026-12-10", succeeded: true)
        XCTAssertFalse(schedule.isDue(now: start + 200, day: "2026-12-10"))
    }

    func testANewDayIsDueWithoutAnySave() {
        var schedule = WidgetSnapshotSchedule()
        schedule.attempted(now: start, day: "2026-12-10", succeeded: true)
        XCTAssertFalse(schedule.isDue(now: start + 10, day: "2026-12-11"), "still no more than once a minute")
        XCTAssertTrue(schedule.isDue(now: start + 61, day: "2026-12-11"))
    }

    func testAFailedWriteIsTriedAgainAfterAMinute() {
        var schedule = WidgetSnapshotSchedule()
        schedule.attempted(now: start, day: "2026-12-10", succeeded: false)
        XCTAssertFalse(schedule.isDue(now: start + 5, day: "2026-12-10"))
        XCTAssertTrue(schedule.isDue(now: start + 60, day: "2026-12-10"))
    }

    func testAClockSetBackwardsDoesNotHoldWritesOff() {
        var schedule = WidgetSnapshotSchedule()
        schedule.attempted(now: start, day: "2026-12-10", succeeded: true)
        schedule.markDirty()
        XCTAssertTrue(schedule.isDue(now: start - 3600, day: "2026-12-10"))
    }
}
