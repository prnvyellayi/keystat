import XCTest
@testable import KeystatCore

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func totals(active: Double = 0, chars: Int = 0, deleted: Int = 0, cleanWords: Int = 0, cleanChars: Int = 0, lines: Int = 0) -> Totals {
    var t = Totals()
    t.activeSeconds = active
    t.chars = chars
    t.deleted = deleted
    t.words = cleanWords
    t.cleanWords = cleanWords
    t.cleanChars = cleanChars
    t.lines = lines
    return t
}

final class GoalTests: XCTestCase {
    func testOldSettingsDecodeWithoutAGoalOrBreaks() throws {
        let old = #"{"gapThreshold":4,"paused":false,"launchAtLogin":true,"rules":{"overrides":{},"excluded":[],"customModes":[]}}"#
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(old.utf8))
        XCTAssertNil(decoded.dailyGoal)
        XCTAssertNil(decoded.breakAfterMinutes)
        XCTAssertEqual(decoded.gapThreshold, 4)
        XCTAssertTrue(decoded.launchAtLogin)
    }

    func testGoalAndBreaksRoundTripAndBadValuesAreTamed() throws {
        var settings = UserSettings()
        settings.dailyGoal = DailyGoal(kind: .words, target: 1500)
        settings.breakAfterMinutes = 50
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(UserSettings.self, from: data), settings)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""kind":"words""#), text)
        XCTAssertTrue(text.contains(#""target":1500"#), text)

        func decode(_ json: String) throws -> UserSettings {
            try JSONDecoder().decode(UserSettings.self, from: Data(json.utf8))
        }
        XCTAssertNil(try decode(#"{"dailyGoal":{"kind":"activeMinutes","target":0}}"#).dailyGoal)
        XCTAssertNil(try decode(#"{"dailyGoal":{"kind":"pages","target":3}}"#).dailyGoal, "an unknown kind is dropped, not fatal")
        XCTAssertEqual(try decode(#"{"dailyGoal":{"kind":"activeMinutes","target":60}}"#).dailyGoal, DailyGoal(kind: .activeMinutes, target: 60))
        XCTAssertEqual(try decode(#"{"breakAfterMinutes":5}"#).breakAfterMinutes, 10)
        XCTAssertEqual(try decode(#"{"breakAfterMinutes":500}"#).breakAfterMinutes, 180)
    }

    func testProgressCountsMinutesOverAllModesAndWordsInDictionaryModesOnly() {
        let day: [(mode: Mode, totals: Totals)] = [
            (mode: .prose, totals: totals(active: 1000, cleanWords: 300)),
            (mode: .coding, totals: totals(active: 1070, cleanWords: 900)),
            (mode: .prompting, totals: totals(active: 0, cleanWords: 50)),
        ]
        // 2070 seconds is 34.5 minutes: whole minutes only.
        XCTAssertEqual(DailyGoal(kind: .activeMinutes, target: 60).progress(day), 34)
        XCTAssertEqual(DailyGoal(kind: .words, target: 1500).progress(day), 350)
    }

    func testStreakEndsTodayWhenTodayIsMet() {
        let progress = ["2026-12-06": 60, "2026-12-07": 75, "2026-12-08": 61, "2026-12-09": 60]
        XCTAssertEqual(Insights.streak(progressByDay: progress, target: 60, today: "2026-12-09", calendar: utc), 4)
    }

    func testStreakIsTheRunEndingYesterdayWhileTodayIsNotMet() {
        let progress = ["2026-12-05": 90, "2026-12-07": 75, "2026-12-08": 61, "2026-12-09": 12]
        // The 6th is missing, so the run is the 7th and 8th.
        XCTAssertEqual(Insights.streak(progressByDay: progress, target: 60, today: "2026-12-09", calendar: utc), 2)
        XCTAssertEqual(Insights.streak(progressByDay: progress, target: 60, today: "2026-12-10", calendar: utc), 0, "yesterday missed too")
    }

    func testStreakIsZeroWithNoDataAndCrossesMonthAndYearEnds() {
        XCTAssertEqual(Insights.streak(progressByDay: [:], target: 60, today: "2026-12-09", calendar: utc), 0)
        XCTAssertEqual(Insights.streak(progressByDay: ["2026-12-09": 59], target: 60, today: "2026-12-09", calendar: utc), 0)
        let progress = ["2026-12-30": 5, "2026-12-31": 5, "2027-01-01": 5, "2027-01-02": 1]
        XCTAssertEqual(Insights.streak(progressByDay: progress, target: 5, today: "2027-01-02", calendar: utc), 3)
        XCTAssertEqual(Insights.streak(progressByDay: progress, target: 0, today: "2027-01-02", calendar: utc), 0, "no target, no streak")
    }

    func testGoalStatusFromPerDayModeTotals() {
        let goal = DailyGoal(kind: .words, target: 100)
        let days: [(day: String, mode: Mode, totals: Totals)] = [
            (day: "2026-12-07", mode: .prose, totals: totals(cleanWords: 60)),
            (day: "2026-12-07", mode: .chat, totals: totals(cleanWords: 40)),
            (day: "2026-12-08", mode: .prose, totals: totals(cleanWords: 120)),
            (day: "2026-12-09", mode: .prose, totals: totals(cleanWords: 30)),
            (day: "2026-12-09", mode: .coding, totals: totals(cleanWords: 500)),
        ]
        let status = Insights.goalStatus(goal, days: days, today: "2026-12-09", calendar: utc)
        XCTAssertEqual(status, GoalStatus(goal: goal, progress: 30, streak: 2))
        XCTAssertFalse(status.isMet)
        XCTAssertEqual(status.fraction, 0.3, accuracy: 1e-9)
        XCTAssertEqual(status.line, "Goal 30 of 100 words · 2-day streak")

        let minutes = GoalStatus(goal: DailyGoal(kind: .activeMinutes, target: 60), progress: 34, streak: 5)
        XCTAssertEqual(minutes.line, "Goal 34 of 60 min · 5-day streak")
        XCTAssertEqual(GoalStatus(goal: goal, progress: 250, streak: 0).fraction, 1)
        XCTAssertEqual(GoalStatus(goal: goal, progress: 0, streak: 0).line, "Goal 0 of 100 words · no streak yet")
    }
}

final class BreakTrackerTests: XCTestCase {
    /// Feeds a key every `step` seconds from `from` up to and including `to`; returns the reports as (time, minutes).
    private func type(_ tracker: inout BreakTracker, from: Double, to: Double, step: Double = 30) -> [(at: Double, minutes: Int)] {
        var reports: [(at: Double, minutes: Int)] = []
        var time = from
        while time <= to {
            if let minutes = tracker.key(at: time) { reports.append((at: time, minutes: minutes)) }
            time += step
        }
        return reports
    }

    func testReportsOnceWhenTheSessionPassesTheThreshold() {
        var tracker = BreakTracker(thresholdMinutes: 50)
        let reports = type(&tracker, from: 1000, to: 1000 + 60 * 60)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.at, 1000 + 50 * 60)
        XCTAssertEqual(reports.first?.minutes, 50)
    }

    func testReportsAgainOnlyAfterAnotherFullThreshold() {
        var tracker = BreakTracker(thresholdMinutes: 10)
        let reports = type(&tracker, from: 0, to: 35 * 60)
        XCTAssertEqual(reports.map(\.minutes), [10, 20, 30])
        XCTAssertEqual(reports.map(\.at), [600, 1200, 1800])
    }

    func testAGapOverFiveMinutesStartsANewSession() {
        var tracker = BreakTracker(thresholdMinutes: 10)
        XCTAssertTrue(type(&tracker, from: 0, to: 9 * 60).isEmpty)
        // 5 minutes and 1 second later: a new session, so the 9 minutes before do not count.
        let reports = type(&tracker, from: 9 * 60 + 301, to: 9 * 60 + 301 + 12 * 60)
        XCTAssertEqual(reports.map(\.minutes), [10])
        XCTAssertEqual(reports.first?.at, 9 * 60 + 301 + 600)
    }

    func testAGapOfExactlyFiveMinutesKeepsTheSession() {
        var tracker = BreakTracker(thresholdMinutes: 10)
        XCTAssertNil(tracker.key(at: 0))
        XCTAssertNil(tracker.key(at: 300))
        XCTAssertEqual(tracker.key(at: 600), 10)
    }

    func testANewSessionAfterAReminderRemindsAtTheThresholdAgain() {
        var tracker = BreakTracker(thresholdMinutes: 10)
        XCTAssertEqual(type(&tracker, from: 0, to: 11 * 60).map(\.minutes), [10])
        let later = type(&tracker, from: 5000, to: 5000 + 11 * 60)
        XCTAssertEqual(later.map(\.at), [5600])
    }

    func testOffNeverReportsAndTurningOnMidSessionCountsTheWholeSession() {
        var tracker = BreakTracker()
        XCTAssertTrue(type(&tracker, from: 0, to: 4 * 3600).isEmpty)
        tracker.thresholdMinutes = 50
        XCTAssertEqual(tracker.key(at: 4 * 3600 + 30), 240, "four hours in, the reminder is overdue")
        XCTAssertNil(tracker.key(at: 4 * 3600 + 60))
        tracker.thresholdMinutes = nil
        XCTAssertTrue(type(&tracker, from: 4 * 3600 + 90, to: 6 * 3600).isEmpty)
    }

    func testEndSessionAndABackwardsClockStartAfresh() {
        var tracker = BreakTracker(thresholdMinutes: 10)
        XCTAssertTrue(type(&tracker, from: 0, to: 9 * 60).isEmpty)
        tracker.endSession()
        XCTAssertEqual(tracker.sessionSeconds, 0)
        XCTAssertTrue(type(&tracker, from: 9 * 60 + 30, to: 18 * 60).isEmpty)
        XCTAssertNil(tracker.key(at: 5), "the clock went backwards: a new session, not a negative one")
        XCTAssertEqual(tracker.sessionSeconds, 0)
    }

    func testMessageCarriesOnlyTheMinuteCount() {
        XCTAssertEqual(BreakTracker.message(minutes: 50), "You've been at the keyboard for 50 minutes. Time for a short break.")
        XCTAssertEqual(BreakTracker.clamp(3), 10)
        XCTAssertEqual(BreakTracker.clamp(999), 180)
        XCTAssertEqual(BreakTracker.clamp(50), 50)
    }
}

final class WeeklyReportTests: XCTestCase {
    private typealias Day = WeeklyReport.Day

    private let week = DayRange(from: "2026-11-30", to: "2026-12-06")
    private let previous = DayRange(from: "2026-11-23", to: "2026-11-29")

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// A day of sentences at `wpm` and `accuracy`, and code at `lpm`.
    private func day(_ name: String, minutes: Double = 30, wpm: Double = 50, accuracy: Double = 0.95, codeMinutes: Double = 0, lpm: Double = 4) -> Day {
        let chars = 10_000
        let sentences = totals(active: minutes * 60, chars: chars, deleted: Int((Double(chars) * (1 - accuracy)).rounded()),
                               cleanWords: Int(wpm * minutes), cleanChars: Int(wpm * minutes * 5))
        let code = codeMinutes > 0 ? totals(active: codeMinutes * 60, chars: 100, lines: Int(lpm * codeMinutes)) : .zero
        return Day(day: name, sentences: sentences, code: code)
    }

    private func burst(_ wpm: Double) -> BurstRecord {
        BurstRecord(start: Date(timeIntervalSince1970: 0), day: "2026-12-01", duration: 60, modeID: "prose",
                    chars: Int(wpm * 5), deleted: 0, words: Int(wpm), cleanWords: Int(wpm), cleanChars: Int(wpm * 5))
    }

    private func report(
        days: [Day], previousDays: [Day] = [], bursts: [BurstRecord] = [], previousBursts: [BurstRecord] = [],
        peak: Insights.PeakWindow? = nil, pairs: [(bigram: String, stat: BigramStat)] = []
    ) -> WeeklyReport {
        WeeklyReport(week: week, previousWeek: previous, days: days, previousDays: previousDays,
                     bursts: bursts, previousBursts: previousBursts, peak: peak, pairs: pairs)
    }

    private let peak = Insights.PeakWindow(startHour: 10, endHour: 12, netWPM: 59, overallNetWPM: 50)

    func testLastCompleteWeekRunsMondayToSunday() {
        // 9 December 2026 is a Wednesday.
        let midweek = WeeklyReport.lastCompleteWeek(now: date(2026, 12, 9), calendar: utc)
        XCTAssertEqual(midweek.week, DayRange(from: "2026-11-30", to: "2026-12-06"))
        XCTAssertEqual(midweek.previous, DayRange(from: "2026-11-23", to: "2026-11-29"))
        // On a Monday the week that ended yesterday is complete.
        XCTAssertEqual(WeeklyReport.lastCompleteWeek(now: date(2026, 12, 7, hour: 0), calendar: utc).week,
                       DayRange(from: "2026-11-30", to: "2026-12-06"))
        // On a Sunday the current week is not over yet.
        XCTAssertEqual(WeeklyReport.lastCompleteWeek(now: date(2026, 12, 6, hour: 23), calendar: utc).week,
                       DayRange(from: "2026-11-23", to: "2026-11-29"))
    }

    func testLastCompleteWeekIgnoresTheCalendarsFirstWeekday() {
        var sundayFirst = utc
        sundayFirst.firstWeekday = 1
        var saturdayFirst = utc
        saturdayFirst.firstWeekday = 7
        for calendar in [sundayFirst, saturdayFirst] {
            XCTAssertEqual(WeeklyReport.lastCompleteWeek(now: date(2026, 12, 9), calendar: calendar).week,
                           DayRange(from: "2026-11-30", to: "2026-12-06"))
        }
    }

    func testFiguresAndTheirChanges() {
        let r = report(
            days: [day("2026-11-30", minutes: 30, wpm: 50, codeMinutes: 10, lpm: 4), day("2026-12-01", minutes: 30, wpm: 60, codeMinutes: 10, lpm: 6)],
            previousDays: [day("2026-11-23", minutes: 40, wpm: 50, codeMinutes: 10, lpm: 4)],
            bursts: [burst(50), burst(60), burst(70)], previousBursts: [burst(40)]
        )
        XCTAssertTrue(r.hasData)
        XCTAssertEqual(r.activeSeconds.value!, 80 * 60, accuracy: 1e-9)
        XCTAssertEqual(r.activeSeconds.previous!, 50 * 60, accuracy: 1e-9)
        XCTAssertEqual(r.activeSeconds.relativeChange!, 0.6, accuracy: 1e-9)
        XCTAssertEqual(r.sentenceNetWPM.value!, 55, accuracy: 1e-9)
        XCTAssertEqual(r.sentenceNetWPM.change!, 5, accuracy: 1e-9)
        XCTAssertEqual(r.codeLinesPerMinute.value!, 5, accuracy: 1e-9)
        XCTAssertEqual(r.codeLinesPerMinute.change!, 1, accuracy: 1e-9)
        XCTAssertEqual(r.medianBurstNetWPM.value!, 60, accuracy: 1e-9)
        XCTAssertEqual(r.medianBurstNetWPM.change!, 20, accuracy: 1e-9)
        XCTAssertEqual(r.bestDay, WeeklyReport.BestDay(day: "2026-12-01", speed: 60, isCode: false))
        XCTAssertNil(r.tip)
    }

    func testChangesAreUnknownWithoutAWeekBefore() {
        let r = report(days: [day("2026-11-30")])
        XCTAssertNil(r.activeSeconds.previous)
        XCTAssertNil(r.activeSeconds.change)
        XCTAssertNil(r.sentenceNetWPM.change)
        XCTAssertNil(r.accuracy.change)
        XCTAssertNil(r.codeLinesPerMinute.value, "no code typed")
        XCTAssertNil(r.tip)
    }

    func testBestDayNeedsFiveMinutesAndFallsBackToCode() {
        let r = report(days: [day("2026-11-30", minutes: 4, wpm: 90), day("2026-12-01", minutes: 10, wpm: 40)])
        XCTAssertEqual(r.bestDay?.day, "2026-12-01")
        let codeOnly = report(days: [
            Day(day: "2026-11-30", code: totals(active: 600, chars: 500, lines: 30)),
            Day(day: "2026-12-01", code: totals(active: 600, chars: 500, lines: 50)),
        ])
        XCTAssertEqual(codeOnly.bestDay, WeeklyReport.BestDay(day: "2026-12-01", speed: 5, isCode: true))
        XCTAssertNil(report(days: [day("2026-11-30", minutes: 2)]).bestDay)
    }

    func testCostliestPairNeedsEnoughUsesAndAnError() {
        let r = report(days: [day("2026-11-30")], pairs: [
            (bigram: "qz", stat: BigramStat(count: 3, errors: 3, costSeconds: 90)),     // too few uses
            (bigram: "er", stat: BigramStat(count: 400, errors: 0, costSeconds: 0)),    // no error
            (bigram: "th", stat: BigramStat(count: 200, errors: 9, costSeconds: 21)),
            (bigram: "ou", stat: BigramStat(count: 90, errors: 4, costSeconds: 12)),
        ])
        XCTAssertEqual(r.costliestPair, WeeklyReport.CostlyPair(bigram: "th", errors: 9, count: 200, costSeconds: 21))
        XCTAssertNil(r.tip, "21 seconds is under the 30-second bar, and there is no peak window")
    }

    func testTipRuleOrder() {
        let costly = [(bigram: "th", stat: BigramStat(count: 200, errors: 30, costSeconds: 45))]
        let cheap = [(bigram: "th", stat: BigramStat(count: 200, errors: 9, costSeconds: 30))]
        let before = [day("2026-11-23", accuracy: 0.96)]

        // Accuracy down exactly 2 points wins over everything else.
        let fell = report(days: [day("2026-11-30", accuracy: 0.94)], previousDays: before, peak: peak, pairs: costly)
        guard case .accuracyFell(let points)? = fell.tip else { return XCTFail("expected the accuracy tip, got \(String(describing: fell.tip))") }
        XCTAssertEqual(points, 2, accuracy: 1e-6)

        // Down 1.9 points: not enough, so the costly pair is next.
        let pair = report(days: [day("2026-11-30", accuracy: 0.941)], previousDays: before, peak: peak, pairs: costly)
        XCTAssertEqual(pair.tip, .costlyPair(bigram: "th", costSeconds: 45))

        // A pair costing exactly 30 s is not over 30 s, so the peak window is next.
        let window = report(days: [day("2026-11-30", accuracy: 0.97)], previousDays: before, peak: peak, pairs: cheap)
        XCTAssertEqual(window.tip, .peakHours(startHour: 10, endHour: 12, uplift: peak.uplift))

        // None of the three: no tip.
        XCTAssertNil(report(days: [day("2026-11-30", accuracy: 0.97)], previousDays: before, pairs: cheap).tip)
    }

    func testTipTexts() {
        XCTAssertEqual(WeeklyReport.Tip.accuracyFell(points: 2.44).text,
                       "Accuracy fell 2.4 points on the week before. Slowing down a little usually costs less time than the corrections do.")
        XCTAssertTrue(WeeklyReport.Tip.costlyPair(bigram: "th", costSeconds: 45).text.contains("\"th\" cost you 45s"))
        XCTAssertTrue(WeeklyReport.Tip.peakHours(startHour: 10, endHour: 12, uplift: 0.18).text.contains("18% faster between 10:00 and 12:00"))
    }

    func testAnEmptyWeekHasNoFiguresAndNoTip() {
        let r = report(days: [], previousDays: [day("2026-11-23")], peak: peak,
                       pairs: [(bigram: "th", stat: BigramStat(count: 200, errors: 30, costSeconds: 45))])
        XCTAssertFalse(r.hasData)
        XCTAssertNil(r.tip)
        XCTAssertNil(r.peak)
        XCTAssertNil(r.bestDay)
        XCTAssertNil(r.sentenceNetWPM.value)
    }

    func testReportLines() {
        let r = report(
            days: [day("2026-11-30", minutes: 30, wpm: 50, codeMinutes: 10, lpm: 4), day("2026-12-01", minutes: 30, wpm: 60, codeMinutes: 10, lpm: 6)],
            previousDays: [day("2026-11-23", minutes: 40, wpm: 50, codeMinutes: 10, lpm: 5)],
            pairs: [(bigram: "th", stat: BigramStat(count: 200, errors: 9, costSeconds: 21))]
        )
        let lines = Dictionary(uniqueKeysWithValues: ReportText.lines(r).map { ($0.label, $0.value) })
        XCTAssertEqual(lines["Active typing"], "1h 20m (+60% on the week before)")
        XCTAssertEqual(lines["Sentences"], "55 wpm net (+5 wpm on the week before)")
        XCTAssertEqual(lines["Code"], "5.0 lines/min (same as the week before)")
        XCTAssertEqual(lines["Accuracy"], "95.0% (same as the week before)")
        XCTAssertEqual(lines["Best day"], "2026-12-01, 60 wpm net")
        XCTAssertEqual(lines["Costliest pair"], "th: 9 slips in 200, 21s lost")
        XCTAssertEqual(lines["Peak hours"], "not enough data yet, or no two-hour window stands out")
        XCTAssertNil(lines["Typical burst"], "no bursts were given")
        XCTAssertTrue(ReportText.lines(report(days: [])).isEmpty)
        // Without a week before there is nothing in brackets.
        let alone = Dictionary(uniqueKeysWithValues: ReportText.lines(report(days: [day("2026-11-30")])).map { ($0.label, $0.value) })
        XCTAssertEqual(alone["Sentences"], "50 wpm net")
    }

    func testSignedFormat() {
        XCTAssertEqual(Format.signed(3.4), "+3")
        XCTAssertEqual(Format.signed(-0.44, digits: 1), "-0.4")
        XCTAssertEqual(Format.signed(-0.04, digits: 1), "0.0")
        XCTAssertEqual(Format.signed(0), "0")
    }
}
