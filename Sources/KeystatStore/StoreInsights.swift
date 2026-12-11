import Foundation
import KeystatCore

/// Insights read straight from the store, so the CLI, the agent and the dashboard agree.
extension Store {
    /// Every day there could be data for, up to `day`.
    private static func everything(upTo day: String) -> DayRange {
        DayRange(from: "0000-00-00", to: day)
    }

    /// Totals per day and mode, with each mode resolved through the person's rules. A mode that
    /// no longer exists is treated as sentences, as it is everywhere else.
    private func days(in range: DayRange, rules: ModeRules) throws -> [(day: String, mode: Mode, totals: Totals)] {
        try totalsByDayAndMode(in: range).map {
            (day: $0.day, mode: rules.mode(id: $0.modeID) ?? Mode(id: $0.modeID, name: $0.modeID, wordRule: .dictionary), totals: $0.totals)
        }
    }

    /// Today's progress towards the daily goal and the streak, or nil when no goal is set.
    /// The streak is worked out from stored days against the goal as it is now.
    public func goalStatus(settings: UserSettings, now: Date = Date(), calendar: Calendar = .current) throws -> GoalStatus? {
        guard let goal = settings.dailyGoal else { return nil }
        let today = DayClock(calendar: calendar).day(now)
        return Insights.goalStatus(
            goal, days: try days(in: Self.everything(upTo: today), rules: settings.rules), today: today, calendar: calendar
        )
    }

    /// The report for the last complete Monday-to-Sunday week before `now`.
    public func weeklyReport(settings: UserSettings, now: Date = Date(), calendar: Calendar = .current) throws -> WeeklyReport {
        let (week, previous) = WeeklyReport.lastCompleteWeek(now: now, calendar: calendar)

        func reportDays(_ range: DayRange) throws -> [WeeklyReport.Day] {
            var byDay: [String: WeeklyReport.Day] = [:]
            for entry in try days(in: range, rules: settings.rules) {
                var day = byDay[entry.day] ?? WeeklyReport.Day(day: entry.day)
                if entry.mode.wordRule == .token { day.code += entry.totals } else { day.sentences += entry.totals }
                byDay[entry.day] = day
            }
            return byDay.values.sorted { $0.day < $1.day }
        }

        // Sentence figures leave code out, as on the dashboard: peak hours and the typical burst
        // read the dictionary-rule modes only. Peak hours look at the 30 days ending with the week.
        let sentenceModes = settings.rules.modeIDs(rule: .dictionary)
        let clock = DayClock(calendar: calendar)
        let weekEnd = clock.date(fromDay: week.to) ?? now
        let month = DayRange.last(30, now: weekEnd, calendar: calendar)
        let peak = Insights.peakWindow(
            byHour: try totalsByHour(in: month, modes: sentenceModes), daysWithData: try daysWithData(in: month, modes: sentenceModes)
        )

        return WeeklyReport(
            week: week, previousWeek: previous,
            days: try reportDays(week), previousDays: try reportDays(previous),
            bursts: try bursts(in: week, modes: sentenceModes), previousBursts: try bursts(in: previous, modes: sentenceModes),
            peak: peak, pairs: try bigrams(in: week).map { (bigram: $0.bigram, stat: $0.stat) }
        )
    }

    /// The shareable card for the last complete week before `now`.
    public func shareCard(settings: UserSettings, now: Date = Date(), calendar: Calendar = .current) throws -> ShareCard {
        let report = try weeklyReport(settings: settings, now: now, calendar: calendar)
        return ShareCard(report: report, byMode: try totalsByMode(in: report.week))
    }
}
