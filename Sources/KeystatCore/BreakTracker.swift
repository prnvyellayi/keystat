import Foundation

/// Decides when a break reminder is due, from the times of key events alone.
///
/// A working session is a run of key events with no gap over five minutes. The tracker reports
/// once when the session's length passes the threshold, and again each time another full threshold
/// of work has passed in the same session. A new session starts the count again.
public struct BreakTracker: Sendable {
    /// Thresholds a person can set, in minutes.
    public static let allowedMinutes: ClosedRange<Int> = 10...180
    /// A longer gap between two key events ends the working session.
    public static let sessionGap: TimeInterval = 300

    public static func clamp(_ minutes: Int) -> Int {
        min(max(minutes, allowedMinutes.lowerBound), allowedMinutes.upperBound)
    }

    /// The reminder's text. The minute count is the only thing in it that comes from typing.
    public static func message(minutes: Int) -> String {
        "You've been at the keyboard for \(minutes) minutes. Time for a short break."
    }

    /// Minutes of work after which to remind. Nil turns reminders off; sessions are still tracked.
    public var thresholdMinutes: Int? {
        didSet {
            guard thresholdMinutes != oldValue else { return }
            nextReminder = thresholdMinutes.map { Double($0) * 60 }
        }
    }

    private var sessionStart: TimeInterval?
    private var lastKey: TimeInterval?
    /// The session length, in seconds, at which the next reminder is due.
    private var nextReminder: TimeInterval?

    public init(thresholdMinutes: Int? = nil) {
        self.thresholdMinutes = thresholdMinutes
        nextReminder = thresholdMinutes.map { Double($0) * 60 }
    }

    /// Length of the working session so far, in seconds.
    public var sessionSeconds: TimeInterval {
        guard let sessionStart, let lastKey else { return 0 }
        return lastKey - sessionStart
    }

    /// Records a key event at `uptime`, seconds on a monotonic clock. Returns the session's length
    /// in whole minutes when a reminder is due, otherwise nil.
    public mutating func key(at uptime: TimeInterval) -> Int? {
        if let lastKey, sessionStart != nil, uptime >= lastKey, uptime - lastKey <= Self.sessionGap {
            self.lastKey = uptime
        } else {
            // The first key, a gap too long, or a clock that went backwards: a new session.
            sessionStart = uptime
            lastKey = uptime
            nextReminder = thresholdMinutes.map { Double($0) * 60 }
        }
        guard let thresholdMinutes, let due = nextReminder, sessionSeconds >= due else { return nil }
        nextReminder = sessionSeconds + Double(thresholdMinutes) * 60
        return Int(sessionSeconds / 60)
    }

    /// Ends the session, for when the Mac sleeps: the monotonic clock stops then, so the gap would
    /// otherwise go unseen.
    public mutating func endSession() {
        sessionStart = nil
        lastKey = nil
        nextReminder = thresholdMinutes.map { Double($0) * 60 }
    }
}
