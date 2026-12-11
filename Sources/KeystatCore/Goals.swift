import Foundation

/// A target to reach each day.
public struct DailyGoal: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Minutes of active typing, over all modes.
        case activeMinutes
        /// Clean words in modes that check words against the dictionary. Code tokens do not count.
        case words
    }

    public var kind: Kind
    public var target: Int

    public init(kind: Kind, target: Int) {
        self.kind = kind
        self.target = target
    }

    /// Targets a person can set: up to a full day of minutes, or 100,000 words.
    public static func targetRange(_ kind: Kind) -> ClosedRange<Int> {
        switch kind {
        case .activeMinutes: return 1...1440
        case .words: return 1...100_000
        }
    }

    public var isValid: Bool { Self.targetRange(kind).contains(target) }

    /// How far one day's typing got towards this goal, in the goal's own unit.
    public func progress<S: Sequence>(_ byMode: S) -> Int where S.Element == (mode: Mode, totals: Totals) {
        switch kind {
        case .activeMinutes:
            return Int(byMode.reduce(0) { $0 + $1.totals.activeSeconds } / 60)
        case .words:
            return byMode.reduce(0) { $0 + ($1.mode.wordRule == .dictionary ? $1.totals.correctWords : 0) }
        }
    }
}

/// A goal with today's progress towards it and the current streak.
public struct GoalStatus: Equatable, Sendable {
    public var goal: DailyGoal
    /// Today's progress, in minutes or words.
    public var progress: Int
    /// Consecutive days, ending today or yesterday, on which the goal was met.
    public var streak: Int

    public init(goal: DailyGoal, progress: Int, streak: Int) {
        self.goal = goal
        self.progress = progress
        self.streak = streak
    }

    public var isMet: Bool { progress >= goal.target }

    /// Progress as a share of the target, capped at 1.
    public var fraction: Double {
        goal.target > 0 ? min(1, Double(progress) / Double(goal.target)) : 0
    }

    /// `34 of 60 min`, `900 of 1500 words`.
    public var progressText: String {
        "\(progress) of \(goal.target) \(goal.kind == .activeMinutes ? "min" : "words")"
    }

    /// `5-day streak`, or `no streak yet`.
    public var streakText: String {
        streak > 0 ? "\(streak)-day streak" : "no streak yet"
    }

    /// `Goal 34 of 60 min · 5-day streak`.
    public var line: String { "Goal \(progressText) · \(streakText)" }
}

extension Insights {
    /// The number of consecutive days, ending today, on which progress reached the target. While
    /// today's goal is not met yet, the streak is the run ending yesterday, so it does not drop
    /// to zero every midnight.
    public static func streak(progressByDay: [String: Int], target: Int, today: String, calendar: Calendar = .current) -> Int {
        let clock = DayClock(calendar: calendar)
        guard target > 0, var date = clock.date(fromDay: today) else { return 0 }
        func met(_ date: Date) -> Bool { (progressByDay[clock.day(date)] ?? 0) >= target }
        func dayBefore(_ date: Date) -> Date? { calendar.date(byAdding: .day, value: -1, to: date) }

        if !met(date) {
            guard let yesterday = dayBefore(date) else { return 0 }
            date = yesterday
        }
        var count = 0
        while met(date) {
            count += 1
            guard let previous = dayBefore(date) else { break }
            date = previous
        }
        return count
    }

    /// Today's progress and the streak, from per-day, per-mode totals.
    public static func goalStatus(
        _ goal: DailyGoal, days: [(day: String, mode: Mode, totals: Totals)], today: String, calendar: Calendar = .current
    ) -> GoalStatus {
        var byDay: [String: [(mode: Mode, totals: Totals)]] = [:]
        for entry in days { byDay[entry.day, default: []].append((mode: entry.mode, totals: entry.totals)) }
        let progress = byDay.mapValues { goal.progress($0) }
        return GoalStatus(
            goal: goal, progress: progress[today] ?? 0,
            streak: streak(progressByDay: progress, target: goal.target, today: today, calendar: calendar)
        )
    }
}
