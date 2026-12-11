import Foundation
import KeystatCore
import KeystatStore

/// `--days N`, or `fallback` when it is not given.
func daysOption(default fallback: Int) throws -> Int {
    try option("--days").map { text -> Int in
        guard let value = Int(text), value > 0 else { throw CLIError(message: "--days needs a positive number.", code: 2) }
        return value
    } ?? fallback
}

/// Speed and accuracy per keyboard and keyboard layout.
func keyboardsCommand() throws {
    let days = try daysOption(default: 30)
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    let rows = try store.keyboardStats(in: range)
    if json {
        try emit([
            "from": range.from, "to": range.to,
            "keyboards": rows.map { row -> [String: Any] in
                ["keyboard": row.keyboard, "layout": row.layout, "layout_name": row.layoutName,
                 "active_seconds": round(row.totals.activeSeconds), "sentence_wpm": round(row.totals.netWPM),
                 "accuracy": round(row.totals.accuracy, 4), "chars": row.totals.chars, "deleted": row.totals.deleted,
                 "words": row.totals.words, "clean_words": row.totals.cleanWords, "clean_chars": row.totals.cleanChars,
                 "lines": row.totals.lines]
            },
        ] as [String: Any])
        return
    }
    print("By keyboard and layout · \(range.from) to \(range.to)")
    guard !rows.isEmpty else {
        print("  Nothing recorded per keyboard in this period. Typing from before keyboards were detected is not split.")
        return
    }
    let keyboardWidth = max(10, (rows.map(\.keyboard.count).max() ?? 0) + 2)
    let layoutWidth = max(8, (rows.map(\.layoutName.count).max() ?? 0) + 2)
    print("  \(pad("Keyboard", keyboardWidth)) \(pad("Layout", layoutWidth)) \(pad("Active", 9)) \(pad("Speed", 9)) Accuracy")
    for row in rows {
        print("  \(pad(row.keyboard, keyboardWidth)) \(pad(row.layoutName, layoutWidth)) \(pad(Format.duration(row.totals.activeSeconds), 9)) \(pad(Format.wpm(row.totals.netWPM) + " wpm", 9)) \(Format.percent(row.totals.accuracy))")
    }
    print("\n  Speed is correct words per active minute, over everything typed, code included.")
    print("  With two keyboards attached, keys are told apart by keyboard type; see the README for the limits.")
}

/// What the shortcut coach has to say about the period.
func coachCommand() throws {
    let days = try daysOption(default: 7)
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    let totals = try store.totals(in: range)
    let lines = ShortcutCoach.lines(totals)
    if json {
        try emit([
            "from": range.from, "to": range.to,
            "arrow_runs": totals.arrowRuns, "arrow_run_keys": totals.arrowRunKeys,
            "delete_runs": totals.deleteRuns, "delete_run_keys": totals.deleteRunKeys,
            "tips": lines,
        ] as [String: Any])
        return
    }
    print("Shortcut coach · \(range.from) to \(range.to)")
    if lines.isEmpty {
        print("  Nothing to suggest: no run of \(KeyRunCounter.minimumLength) or more arrow keys or deletes in coding and terminal apps in this period.")
        return
    }
    for line in lines { print("  \(line)") }
    print("\n  A long run is \(KeyRunCounter.minimumLength) or more presses in a row, each under a second after the one before,")
    print("  in coding and terminal apps. A held key counts once for each repeat.")
}

// MARK: - Notifications that are simply on or off

/// An on-or-off notification setting and whether notifications can arrive, in one line.
func notificationLine(on: Bool, _ state: AgentState?, alive: Bool) -> String {
    guard on else { return "off" }
    let reported = alive ? (state?.breakReminderStatus ?? "unknown: this agent does not report it") : "unknown: the agent is not running"
    return "on (notifications: \(reported))"
}

/// Why a notification that is switched on is not arriving, or nil when nothing is wrong.
func notificationWarning(_ name: String, on: Bool, _ state: AgentState?, alive: Bool) -> String? {
    guard on else { return nil }
    guard alive else { return "\(name) are on, but the agent is not running, so none will arrive." }
    guard let reported = state?.breakReminderStatus else {
        return "\(name) are on, but the running agent does not report whether it can post them. Restart Keystat."
    }
    return reported == "on" ? nil : "\(name) are NOT arriving: \(reported)."
}

/// Reads `on` or `off` as the only argument and applies it; with no argument changes nothing.
/// Waits a moment after switching on, while the agent asks macOS for permission to notify.
func applyOnOff(usage: String, _ change: @escaping (inout UserSettings, Bool) -> Void, store: Store) throws {
    guard let choice = arguments.first else { return }
    guard arguments.count == 1, choice == "on" || choice == "off" else { throw CLIError(message: usage, code: 2) }
    try store.updateSettings { change(&$0, choice == "on") }
    Store.notifySettingsChanged()
    if choice == "on", agentIsAlive(try store.loadAgentState()) { Thread.sleep(forTimeInterval: 1.5) }
}

func fatigueCommand() throws {
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: keystat fatigue [on|off]", { $0.fatigueNudges = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let warning = notificationWarning("Fatigue nudges", on: settings.fatigueNudges, state, alive: alive)
    if json {
        try emit([
            "fatigue_nudges": settings.fatigueNudges,
            "status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "agent_running": alive, "warning": warning ?? NSNull(),
        ] as [String: Any])
    } else {
        print("Fatigue nudges: \(notificationLine(on: settings.fatigueNudges, state, alive: alive))")
        if settings.fatigueNudges {
            print("One notification per working session, when the last two of at least four ten-minute windows are")
            print("15% slower than the first two and have 1.5 points more backspaces. Windows need 200 characters.")
        }
    }
    if let warning, !json { warn(warning) }
}

/// `keystat report notify [on|off]`: the weekly report as a notification.
func reportNotifyCommand() throws {
    arguments.removeFirst()   // "notify"
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: keystat report notify [on|off]", { $0.weeklyReportNotification = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let on = settings.weeklyReportNotification
    let warning = notificationWarning("Weekly report notifications", on: on, state, alive: alive)
    if json {
        try emit([
            "weekly_report_notification": on,
            "status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "last_notified_week": try store.weeklyReportNotifiedWeek() ?? NSNull(),
            "agent_running": alive, "warning": warning ?? NSNull(),
        ] as [String: Any])
    } else {
        print("Weekly report notification: \(notificationLine(on: on, state, alive: alive))")
        if on {
            print("Posted once a week, the first time Keystat is running on or after Monday 09:00. Clicking it opens the dashboard.")
            if let week = try store.weeklyReportNotifiedWeek() { print("Last posted in the week of \(week).") }
        }
    }
    if let warning, !json { warn(warning) }
}
