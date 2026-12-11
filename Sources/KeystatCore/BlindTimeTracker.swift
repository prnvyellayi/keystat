import Foundation

/// Adds up the time Secure Event Input hid keystrokes, per hour and per app holding it.
///
/// Fed the secure-input state on each poll. The time between two polls counts as blind only when
/// both saw secure input on. It goes to the hour and holder of the later poll.
public struct BlindTimeTracker: Sendable {
    public struct Key: Hashable, Sendable {
        /// Local calendar day, `yyyy-MM-dd`.
        public var day: String
        public var hour: Int
        /// Bundle identifier of the app holding Secure Input, or `unknownHolder`.
        public var holder: String

        public init(day: String, hour: Int, holder: String) {
            self.day = day
            self.hour = hour
            self.holder = holder
        }
    }

    public static let unknownHolder = "unknown"
    /// A longer interval between polls means the Mac slept or the process stalled; it is not counted.
    public static let longestInterval: TimeInterval = 10

    private var clock: DayClock
    private var last: (uptime: TimeInterval, blind: Bool)?
    private var pending: [Key: Double] = [:]

    public init(calendar: Calendar = .current) {
        clock = DayClock(calendar: calendar)
    }

    /// Records one poll. `now` is seconds on a monotonic clock; `wall` only picks the day and hour.
    public mutating func poll(now: TimeInterval, wall: Date, blind: Bool, holder: String?) {
        defer { last = (now, blind) }
        guard blind, let last, last.blind else { return }
        let interval = now - last.uptime
        guard interval > 0, interval <= Self.longestInterval else { return }
        let (day, hour) = clock.dayHour(wall)
        let name = holder.flatMap { $0.isEmpty ? nil : $0 } ?? Self.unknownHolder
        pending[Key(day: day, hour: hour, holder: name), default: 0] += interval
    }

    /// Hands over the blind seconds not yet saved and forgets them. The poll state is kept, so
    /// blind time keeps accruing across a drain.
    public mutating func drain() -> [Key: Double] {
        let out = pending
        pending = [:]
        return out
    }
}
