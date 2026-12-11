import Foundation

/// User settings, shared by the agent, the dashboard and the CLI.
public struct UserSettings: Codable, Equatable, Sendable {
    public static let gapRange: ClosedRange<Double> = 2...10

    /// Pause threshold in seconds. The PRD allows 2 to 10.
    public var gapThreshold: Double = 3
    public var rules = ModeRules()
    public var paused = false
    /// When a timed pause ends. Nil with `paused` set means paused until resumed.
    public var pauseEnds: Date?
    /// When the person accepted the privacy rules. Capture never starts before this is set.
    public var consentedAt: Date?
    public var launchAtLogin = false
    /// What the person wants to reach each day. Nil means no goal.
    public var dailyGoal: DailyGoal?
    /// Minutes of unbroken keyboard use after which a break reminder is posted. Nil means off.
    public var breakAfterMinutes: Int?
    /// Post a notification when typing slows and corrections rise over a working session.
    public var fatigueNudges = false
    /// Post the weekly report as a notification, once a week from Monday 09:00.
    public var weeklyReportNotification = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let gap = try c.decodeIfPresent(Double.self, forKey: .gapThreshold) ?? 3
        gapThreshold = min(max(gap, Self.gapRange.lowerBound), Self.gapRange.upperBound)
        rules = try c.decodeIfPresent(ModeRules.self, forKey: .rules) ?? ModeRules()
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        pauseEnds = try c.decodeIfPresent(Date.self, forKey: .pauseEnds)
        consentedAt = try c.decodeIfPresent(Date.self, forKey: .consentedAt)
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        // A goal this build cannot read (an unknown kind, a target out of range) is dropped, not fatal.
        dailyGoal = ((try? c.decodeIfPresent(DailyGoal.self, forKey: .dailyGoal)) ?? nil).flatMap { $0.isValid ? $0 : nil }
        breakAfterMinutes = try c.decodeIfPresent(Int.self, forKey: .breakAfterMinutes).map(BreakTracker.clamp)
        fatigueNudges = try c.decodeIfPresent(Bool.self, forKey: .fatigueNudges) ?? false
        weeklyReportNotification = try c.decodeIfPresent(Bool.self, forKey: .weeklyReportNotification) ?? false
    }

    public func isPaused(at now: Date = Date()) -> Bool {
        guard paused else { return false }
        if let pauseEnds { return now < pauseEnds }
        return true
    }

    public mutating func pause(for duration: TimeInterval?, now: Date = Date()) {
        paused = true
        pauseEnds = duration.map { now.addingTimeInterval($0) }
    }

    public mutating func resume() {
        paused = false
        pauseEnds = nil
    }
}

/// What the agent reports about itself, for `keystat status` and the dashboard.
public struct AgentState: Codable, Equatable, Sendable {
    public var pid: Int32
    public var startedAt: Date
    public var updatedAt: Date
    public var appPath: String
    public var permissionGranted = false
    /// The event tap exists and is enabled.
    public var tapRunning = false
    /// Mode of the frontmost app. Nil when it is excluded or capture is off.
    public var modeID: String?
    public var frontmostExcluded = false
    /// Another app has Secure Event Input on (a password field, or Terminal's Secure Keyboard Entry).
    public var secureInputActive = false
    /// Who holds Secure Event Input while it is on: a bundle identifier, or "unknown".
    public var secureInputHolder: String?
    public var composingInputSource = false
    public var paused = false
    /// Key events the tap delivered since launch.
    public var eventsSeen = 0
    /// Events dropped because another program generated them (text expanders, automation).
    public var eventsSynthetic = 0
    public var loginItemStatus: String?
    /// Whether notifications (break reminders, fatigue nudges, the weekly report) can reach the person: "on", "off"
    /// when none is switched on, or why not (notifications denied, not running from the app
    /// bundle). Nil from an agent built before break reminders.
    public var breakReminderStatus: String?
    public var lastError: String?
    /// Whether the default microphone is in use, as last polled: typing then counts as during a
    /// call. Nil when the Mac has no input device, the question failed, or the agent predates it.
    public var microphoneInUse: Bool?
    /// The editor extension, if one is vouching right now: the language of the document in front
    /// of a focused editor window, or "connected" when that window shows no countable document.
    /// Nil when no extension has reported within the last few seconds from a focused window.
    public var editorExtension: String?

    public init(pid: Int32, startedAt: Date, appPath: String) {
        self.pid = pid
        self.startedAt = startedAt
        self.updatedAt = startedAt
        self.appPath = appPath
    }
}

/// The privacy rules, shown before the permission prompt in the app and in `keystat setup`.
public enum PrivacyRules {
    public static let rules: [String] = [
        "No typed text is ever written to disk, logged or sent over the network. A word stays in memory only until it is checked, then it is overwritten.",
        "What is stored is counts and timings only: per key, per letter pair, per hour, per mode, per keyboard and keyboard layout (by their names), plus the length of each typing burst.",
        "Everything stays on this Mac. This build has no network code at all.",
        "Excluded apps record nothing, not even counts. While a password field or other secure input is active, macOS hides every keystroke; Keystat records only how long that lasted and which app held it.",
        "You can see exactly what is stored, and delete all of it, at any time.",
    ]

    public static let inputMonitoringReason =
        "macOS requires the Input Monitoring permission for any app that measures typing in other apps. Only you can grant it, in System Settings."
}
