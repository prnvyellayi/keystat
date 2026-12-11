import Foundation

/// Notices when typing slows and corrections rise over one working session.
///
/// It is fed the time of each key event and whether the key was a character, a backspace or
/// something else; it never sees which key. The rule:
///
/// - A working session is a run of key events with no gap over five minutes.
/// - The session is cut into ten-minute windows counted from its first key. A window with fewer
///   than 200 characters says too little and is left out.
/// - Once four windows have been kept, the last two together are set against the first two.
///   Fatigue is reported, once per session, when the last two are at least 15% slower in
///   characters per active minute and their share of backspaces among typing keys is at least
///   1.5 percentage points higher.
///
/// Active time is the sum of gaps of up to three seconds between typing keys, as for bursts with
/// the default pause threshold. A window is judged when the first key after it arrives.
public struct FatigueDetector: Sendable {
    public enum Key: Sendable {
        case character
        case backspace
        /// Arrows, shortcuts, held keys: they keep the session going and count for nothing else.
        case other
    }

    public static let sessionGap: TimeInterval = 300
    public static let windowSeconds: TimeInterval = 600
    public static let minimumWindowCharacters = 200
    public static let windowsNeeded = 4
    /// The last two windows must be at least this much slower, as a fraction.
    public static let slowdown = 0.15
    /// The backspace share must be at least this much higher, as a fraction (0.015 is 1.5 points).
    public static let backspaceRise = 0.015
    public static let activeGap: TimeInterval = 3

    /// The nudge's text. Nothing in it comes from what was typed.
    public static let message = "Your typing has slowed and corrections are up over this session. A short break may help."

    struct Window: Equatable, Sendable {
        var characters = 0
        var backspaces = 0
        var activeSeconds = 0.0

        static func + (a: Window, b: Window) -> Window {
            Window(characters: a.characters + b.characters, backspaces: a.backspaces + b.backspaces,
                   activeSeconds: a.activeSeconds + b.activeSeconds)
        }

        var charactersPerMinute: Double? { activeSeconds > 0 ? Double(characters) / (activeSeconds / 60) : nil }
        var backspaceShare: Double? {
            let typed = characters + backspaces
            return typed > 0 ? Double(backspaces) / Double(typed) : nil
        }
    }

    private var sessionStart: TimeInterval?
    private var lastKey: TimeInterval?
    private var lastTypingKey: TimeInterval?
    private var windowIndex = 0
    private var current = Window()
    /// The first two windows kept in this session, and the two kept most recently.
    private var first: [Window] = []
    private var recent: [Window] = []
    private var keptCount = 0
    private var reported = false

    public init() {}

    /// Windows kept so far in this session.
    public var windowsKept: Int { keptCount }

    /// Records a key event at `uptime`, seconds on a monotonic clock. Returns true when fatigue
    /// is to be reported now; at most once per session.
    public mutating func key(at uptime: TimeInterval, _ kind: Key) -> Bool {
        if let lastKey, let start = sessionStart, uptime >= lastKey, uptime - lastKey <= Self.sessionGap {
            self.lastKey = uptime
            let index = Int((uptime - start) / Self.windowSeconds)
            if index != windowIndex {
                closeWindow()
                windowIndex = index
            }
        } else {
            // The first key, a gap too long, or a clock that went backwards: a new session.
            endSession()
            sessionStart = uptime
            lastKey = uptime
        }

        var report = false
        if !reported, isFatigued {
            reported = true
            report = true
        }

        guard kind != .other else { return report }
        if let previous = lastTypingKey, uptime - previous <= Self.activeGap {
            current.activeSeconds += uptime - previous
        }
        lastTypingKey = uptime
        if kind == .character { current.characters += 1 } else { current.backspaces += 1 }
        return report
    }

    /// Ends the session, for when the Mac sleeps: the monotonic clock stops then, so the gap would
    /// otherwise go unseen.
    public mutating func endSession() {
        sessionStart = nil
        lastKey = nil
        lastTypingKey = nil
        windowIndex = 0
        current = Window()
        first = []
        recent = []
        keptCount = 0
        reported = false
    }

    private mutating func closeWindow() {
        defer { current = Window() }
        guard current.characters >= Self.minimumWindowCharacters else { return }
        keptCount += 1
        if first.count < 2 { first.append(current) }
        recent.append(current)
        if recent.count > 2 { recent.removeFirst() }
    }

    private var isFatigued: Bool {
        guard keptCount >= Self.windowsNeeded, first.count == 2, recent.count == 2 else { return false }
        let early = first[0] + first[1]
        let late = recent[0] + recent[1]
        guard let earlySpeed = early.charactersPerMinute, let lateSpeed = late.charactersPerMinute,
              let earlyShare = early.backspaceShare, let lateShare = late.backspaceShare else { return false }
        // A hair of slack, so figures that sit exactly on a threshold are not lost to rounding.
        return lateSpeed <= earlySpeed * (1 - Self.slowdown) + 1e-9
            && lateShare - earlyShare >= Self.backspaceRise - 1e-12
    }
}
