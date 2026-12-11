import Foundation

/// Turns wall-clock times into local day and hour buckets.
public struct DayClock: Sendable {
    public var calendar: Calendar

    private var cachedHour: DateInterval?
    private var cachedDay = ""
    private var cachedHourValue = 0

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    /// The day (`yyyy-MM-dd`) and hour (0 to 23) a moment falls in. Cached per hour, since it runs on every keystroke.
    public mutating func dayHour(_ date: Date) -> (day: String, hour: Int) {
        if let cachedHour, cachedHour.start <= date, date < cachedHour.end {
            return (cachedDay, cachedHourValue)
        }
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        cachedDay = Self.format(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        cachedHourValue = parts.hour ?? 0
        cachedHour = calendar.dateInterval(of: .hour, for: date)
        return (cachedDay, cachedHourValue)
    }

    public func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return Self.format(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    public func date(fromDay day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func format(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// An inclusive range of local days.
public struct DayRange: Equatable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }

    /// The `count` days ending today.
    public static func last(_ count: Int, now: Date = Date(), calendar: Calendar = .current) -> DayRange {
        let clock = DayClock(calendar: calendar)
        let start = calendar.date(byAdding: .day, value: -(max(1, count) - 1), to: now) ?? now
        return DayRange(from: clock.day(start), to: clock.day(now))
    }

    public static func today(now: Date = Date(), calendar: Calendar = .current) -> DayRange {
        last(1, now: now, calendar: calendar)
    }
}
