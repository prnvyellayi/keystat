import AppKit
import KeystatCore
import KeystatStore

// The `keystat` command-line tool. It reads the same database as the agent and changes settings
// through it; it never listens to keys itself.

struct CLIError: Error {
    var message: String
    var code: Int32 = 1
}

var arguments = Array(CommandLine.arguments.dropFirst())

func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}

let json = flag("--json")
let assumeYes = flag("--yes")

func emit(_ object: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func warn(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func confirm(_ question: String) -> Bool {
    if assumeYes { return true }
    print("\(question) Type yes to continue: ", terminator: "")
    return readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
}

/// Opens the store. Read-only commands stop here if Keystat has never run, instead of printing zeros.
func openStore(mustExist: Bool) throws -> Store {
    if mustExist, !FileManager.default.fileExists(atPath: Store.defaultURL.path) {
        throw CLIError(message: "No data yet: Keystat has not run on this Mac. Run `keystat setup`.")
    }
    return try Store()
}

func agentIsAlive(_ state: AgentState?) -> Bool {
    guard let state else { return false }
    return kill(state.pid, 0) == 0
}

func noteIfAgentDown(_ store: Store) throws {
    if !agentIsAlive(try store.loadAgentState()) {
        warn("Note: the Keystat agent is not running, so this takes effect when it next starts.")
    }
}

func round(_ value: Double?, _ places: Int = 1) -> Any {
    guard let value else { return NSNull() }
    let factor = pow(10, Double(places))
    return (value * factor).rounded() / factor
}

func summary(_ t: Totals) -> [String: Any] {
    [
        "net_wpm": round(t.netWPM), "gross_wpm": round(t.grossWPM), "accuracy": round(t.accuracy, 4),
        "active_seconds": round(t.activeSeconds), "session_seconds": round(t.sessionSeconds),
        "chars": t.chars, "deleted": t.deleted,
        "lines": t.lines, "lines_per_minute": round(t.linesPerMinute),
        "words": t.words, "clean_words": t.cleanWords, "clean_chars": t.cleanChars, "correct_words": t.correctWords, "unknown_words": t.wrongWords, "nav_keys": t.navKeys, "shortcut_keys": t.shortcutKeys,
        "correction_seconds_per_hour": round(t.correctionSecondsPerHour), "rhythm_cv": round(t.rhythmCV, 3),
        "call_seconds": round(t.callSeconds), "call_chars": t.callChars,
    ]
}

/// A secure-input holder as a person would know it: the app's name when the bundle identifier
/// belongs to an installed app, otherwise the identifier itself.
func holderName(_ holder: String) -> String {
    if holder == "unknown" { return "an app Keystat could not identify" }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: holder) else { return holder }
    return "\(url.deletingPathExtension().lastPathComponent) (\(holder))"
}

/// Time at the keyboard, and time capture was blind, for the text summaries.
func printSessionAndBlind(_ totals: Totals, _ blind: [(holder: String, seconds: Double)]) {
    if totals.sessionSeconds > 0 {
        print("  Working session \(Format.duration(totals.sessionSeconds)) (keyboard use with no gap over 5 minutes)")
    }
    if let calls = CallNote.line(totals) { print("  \(calls)") }
    let blindSeconds = blind.reduce(0) { $0 + $1.seconds }
    if blindSeconds > 0, let top = blind.first {
        let share = blind.count > 1 ? ", \(Format.duration(top.seconds)) of it" : ""
        print("  Blind \(Format.duration(blindSeconds)): secure input hid your keys, held longest by \(holderName(top.holder))\(share)")
    }
}

func blindJSON(_ blind: [(holder: String, seconds: Double)]) -> [String: Any] {
    [
        "blind_seconds": round(blind.reduce(0) { $0 + $1.seconds }),
        "blind_by_holder": blind.map { ["holder": $0.holder, "seconds": round($0.seconds)] as [String: Any] },
    ]
}

func modeName(_ id: String, _ rules: ModeRules) -> String {
    rules.mode(id: id)?.name ?? id
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

func printModes(_ allModes: [String: Totals], _ rules: ModeRules) {
    // A mode with time at the keyboard but nothing typed has no speed or accuracy to print.
    let byMode = allModes.filter { $0.value.hasTyping }
    guard !byMode.isEmpty else { return }
    print("\nBy mode")
    for (id, t) in byMode.sorted(by: { $0.value.activeSeconds > $1.value.activeSeconds }) {
        let rule = rules.mode(id: id)?.wordRule ?? .dictionary
        print("  \(pad(modeName(id, rules), 10)) \(pad(Format.speed(t, rule: rule), 15)) \(pad(Format.percent(t.accuracy), 7)) \(Format.duration(t.activeSeconds))")
    }
}

/// Typing split into sentences and code. A mode the rules no longer know counts as sentences.
func splitByRule(_ byMode: [String: Totals], _ rules: ModeRules) -> (sentences: Totals, code: Totals) {
    byMode.map { (mode: rules.mode(id: $0.key) ?? Mode(id: $0.key, name: $0.key, wordRule: .dictionary), totals: $0.value) }.splitByRule()
}

/// The `sentences` and `code` objects of the JSON summaries.
func splitJSON(_ byMode: [String: Totals], _ rules: ModeRules) -> [String: Any] {
    let split = splitByRule(byMode, rules)
    return ["sentences": summary(split.sentences), "code": summary(split.code)]
}

/// The headline line: sentences in words per minute, code in lines per minute.
func headline(_ totals: Totals, _ byMode: [String: Totals], _ rules: ModeRules) -> String {
    let split = splitByRule(byMode, rules)
    var parts: [String] = []
    if !split.sentences.isEmpty { parts.append("sentences \(Format.wpm(split.sentences.netWPM)) wpm net") }
    if !split.code.isEmpty { parts.append("code \(Format.linesPerMinute(split.code.linesPerMinute)) lines/min") }
    parts.append("accuracy \(Format.percent(totals.accuracy))")
    parts.append("active \(Format.duration(totals.activeSeconds))")
    return "  " + parts.joined(separator: " · ")
}

// MARK: - Apps

/// Finds an app's bundle identifier from a name ("Slack"), a path, or a bundle identifier.
func resolveApp(_ argument: String) throws -> (bundleID: String, name: String) {
    let workspace = NSWorkspace.shared
    if let url = workspace.urlForApplication(withBundleIdentifier: argument) {
        return (argument, url.deletingPathExtension().lastPathComponent)
    }
    var candidates: [URL] = []
    if argument.hasSuffix(".app") { candidates.append(URL(fileURLWithPath: argument)) }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    for directory in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", "\(home)/Applications"] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        for entry in entries where entry.lowercased() == argument.lowercased() + ".app" {
            candidates.append(URL(fileURLWithPath: directory).appendingPathComponent(entry))
        }
    }
    for url in candidates {
        if let id = Bundle(url: url)?.bundleIdentifier {
            return (id, url.deletingPathExtension().lastPathComponent)
        }
    }
    // Accept a bundle identifier for an app that is not installed here.
    if argument.contains("."), !argument.contains(" "), !argument.contains("/") {
        warn("Note: no installed app has the bundle identifier \(argument); saving the rule anyway.")
        return (argument, argument)
    }
    throw CLIError(message: "No app named \"\(argument)\" found. Use the name as shown in Finder, or its bundle identifier.")
}

/// The Keystat.app this tool belongs to.
func locateApp(_ state: AgentState?) -> URL? {
    var candidates: [URL] = []
    if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
        candidates.append(executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
    }
    if let path = state?.appPath { candidates.append(URL(fileURLWithPath: path)) }
    candidates.append(URL(fileURLWithPath: "/Applications/Keystat.app"))
    candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Keystat.app"))
    return candidates.first {
        $0.pathExtension == "app" && FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/MacOS/KeystatAgent").path)
    }
}

// MARK: - Commands

/// The agent reports the language in front of a focused editor window, or "connected" when the
/// extension is alive there without a countable document.
func editorExtensionLine(_ reported: String?) -> String {
    guard let reported else { return "not detected" }
    return reported == "connected" ? "connected" : "connected (\(reported))"
}

/// The break-reminder setting and whether reminders can arrive, in one line.
func breakLine(_ settings: UserSettings, _ state: AgentState?, alive: Bool) -> String {
    guard let minutes = settings.breakAfterMinutes else { return "off" }
    let reported = alive ? (state?.breakReminderStatus ?? "unknown: this agent does not report it") : "unknown: the agent is not running"
    return "after \(minutes) minutes of keyboard use (notifications: \(reported))"
}

/// Why break reminders are not arriving although they are turned on, or nil when nothing is wrong.
func breakWarning(_ settings: UserSettings, _ state: AgentState?, alive: Bool) -> String? {
    guard settings.breakAfterMinutes != nil else { return nil }
    guard alive else { return "Break reminders are on, but the agent is not running, so none will arrive." }
    guard let reported = state?.breakReminderStatus else {
        return "Break reminders are on, but the running agent does not report whether it can post them. Restart Keystat."
    }
    return reported == "on" ? nil : "Break reminders are NOT arriving: \(reported)."
}

func status() throws -> Int32 {
    let store = try openStore(mustExist: true)
    let state = try store.loadAgentState()
    let settings = try store.loadSettings()
    let alive = agentIsAlive(state)
    // While another app holds secure input the tap is on but receives nothing.
    let blind = alive && (state?.tapRunning ?? false) && (state?.secureInputActive ?? false)
    let capturing = alive && (state?.tapRunning ?? false) && !blind

    var reason = ""
    if state == nil { reason = "the agent has never run" }
    else if !alive { reason = "the agent is not running" }
    else if settings.consentedAt == nil { reason = "the privacy rules have not been accepted; run `keystat setup`" }
    else if state?.permissionGranted == false { reason = "Input Monitoring is not granted in System Settings → Privacy & Security" }
    else if settings.isPaused() { reason = "paused" + (settings.pauseEnds.map { " until \($0.formatted(date: .omitted, time: .shortened))" } ?? "") }
    else if state?.frontmostExcluded == true { reason = "the frontmost app is excluded" }
    else if blind { reason = "blind while another app holds secure input" }
    else if !capturing { reason = "the event tap is off" }

    var warnings: [String] = []
    if let path = state?.appPath, path.hasSuffix(".app"), !FileManager.default.fileExists(atPath: path) {
        warnings.append("The app was at \(path) when it last ran and is no longer there. If it was moved or reinstalled, macOS may ask for Input Monitoring again.")
    }
    if alive, state?.secureInputActive == true {
        let holder = state?.secureInputHolder.map(holderName) ?? "an app Keystat could not identify"
        warnings.append("Secure input is held by \(holder) (a password field, or Terminal's Secure Keyboard Entry): keys are not measurable right now.")
    }
    if alive, state?.composingInputSource == true {
        warnings.append("A composing input method is active: characters are counted, words are not.")
    }
    if alive, let error = state?.lastError { warnings.append("Last error: \(error)") }
    if let warning = breakWarning(settings, state, alive: alive) { warnings.append(warning) }
    if let warning = notificationWarning("Fatigue nudges", on: settings.fatigueNudges, state, alive: alive) { warnings.append(warning) }
    if let warning = notificationWarning("Weekly report notifications", on: settings.weeklyReportNotification, state, alive: alive) { warnings.append(warning) }

    if json {
        try emit([
            "capturing": capturing, "reason": reason, "agent_running": alive,
            "permission_granted": state?.permissionGranted ?? false, "paused": settings.isPaused(),
            "mode": (alive ? state?.modeID : nil) ?? NSNull(), "pid": state.map { Int($0.pid) } ?? NSNull(),
            "events_seen": state?.eventsSeen ?? 0, "events_dropped_synthetic": state?.eventsSynthetic ?? 0,
            "login_item": state?.loginItemStatus ?? NSNull(), "warnings": warnings,
            "editor_extension": (alive ? state?.editorExtension : nil) ?? NSNull(),
            "break_after_minutes": settings.breakAfterMinutes ?? NSNull(),
            "fatigue_nudges": settings.fatigueNudges,
            "weekly_report_notification": settings.weeklyReportNotification,
            "break_reminder_status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "microphone_in_use": (alive ? state?.microphoneInUse : nil) ?? NSNull(),
            "secure_input_holder": (alive && state?.secureInputActive == true ? state?.secureInputHolder ?? "unknown" : nil) ?? NSNull(),
        ] as [String: Any])
    } else {
        print("Capture     \(capturing ? "running" : "OFF: \(reason)")")
        if let state, alive {
            print("Mode        \(state.modeID.map { modeName($0, settings.rules) } ?? "none")")
            print("Permission  \(state.permissionGranted ? "Input Monitoring granted" : "Input Monitoring NOT granted")")
            print("Agent       pid \(state.pid), \(state.appPath)")
            print("Key events  \(state.eventsSeen) seen since launch, \(state.eventsSynthetic) dropped as program-generated")
            print("Login item  \(state.loginItemStatus ?? "unknown")")
            print("Editor ext. \(editorExtensionLine(state.editorExtension))")
            print("Microphone  \(state.microphoneInUse.map { $0 ? "in use: typing counts as during a call" : "not in use" } ?? "unknown: no input device, or this agent does not report it")")
        }
        print("Breaks      \(breakLine(settings, state, alive: alive))")
        print("Fatigue     \(notificationLine(on: settings.fatigueNudges, state, alive: alive))")
        print("Weekly note \(notificationLine(on: settings.weeklyReportNotification, state, alive: alive))")
        for warning in warnings { print("Warning     \(warning)") }
    }
    return capturing ? 0 : 1
}

func today() throws {
    let store = try openStore(mustExist: true)
    let range = DayRange.today()
    let totals = try store.totals(in: range)
    let byMode = try store.totalsByMode(in: range)
    let settings = try store.loadSettings()
    let rules = settings.rules
    let blind = try store.blindByHolder(in: range)
    let goal = try store.goalStatus(settings: settings)
    if json {
        var object = summary(totals)
        object["day"] = range.to
        if let goal { object["goal"] = goalJSON(goal) }
        var modes = byMode.mapValues(summary)
        // Per-mode extras, where the stored counts support them.
        if let terminal = byMode[Mode.terminal.id] {
            modes[Mode.terminal.id]?["retype_rate"] = round(terminal.retypeRate, 4)
        }
        if byMode[Mode.chat.id] != nil {
            let bursts = try store.bursts(in: range, mode: Mode.chat.id)
            modes[Mode.chat.id]?["message_bursts"] = bursts.count
            modes[Mode.chat.id]?["median_burst_seconds"] = round(Insights.medianBurstSeconds(bursts))
        }
        object["modes"] = modes
        object.merge(splitJSON(byMode, rules)) { _, new in new }
        object.merge(blindJSON(blind)) { _, new in new }
        try addAllMacs(&object, store, range, own: byMode, rules)
        try emit(object)
        return
    }
    print("Today · \(range.to)")
    if totals.isEmpty {
        print("  No typing recorded yet today.")
        printSessionAndBlind(totals, blind)
        if let goal { print("  \(goal.line)") }
        try printAllMacs(store, range, own: byMode, rules)
        return
    }
    print(headline(totals, byMode, rules))
    printSessionAndBlind(totals, blind)
    if let goal { print("  \(goal.line)\(goal.isMet ? " · met" : "")") }
    printModes(byMode, rules)
    try printAllMacs(store, range, own: byMode, rules)
}

// MARK: - Goal, breaks, report

func goalJSON(_ status: GoalStatus) -> [String: Any] {
    [
        "kind": status.goal.kind == .activeMinutes ? "minutes" : "words", "target": status.goal.target,
        "progress": status.progress, "met": status.isMet, "streak_days": status.streak,
    ]
}

func goalCommand() throws {
    let usage = "Usage: keystat goal [minutes <n> | words <n> | off]"
    let store = try openStore(mustExist: false)
    if let choice = arguments.first {
        var goal: DailyGoal?
        switch choice {
        case "off":
            guard arguments.count == 1 else { throw CLIError(message: usage, code: 2) }
        case "minutes", "words":
            let kind: DailyGoal.Kind = choice == "minutes" ? .activeMinutes : .words
            let allowed = DailyGoal.targetRange(kind)
            guard arguments.count == 2, let target = Int(arguments[1]), allowed.contains(target) else {
                throw CLIError(message: "\(usage)\nThe target is a whole number from \(allowed.lowerBound) to \(allowed.upperBound).", code: 2)
            }
            goal = DailyGoal(kind: kind, target: target)
        default:
            throw CLIError(message: usage, code: 2)
        }
        try store.updateSettings { $0.dailyGoal = goal }
        Store.notifySettingsChanged()
    }
    let status = try store.goalStatus(settings: try store.loadSettings())
    if json {
        try emit(["goal": status.map(goalJSON) ?? NSNull()] as [String: Any])
        return
    }
    guard let status else {
        print("No daily goal. Set one with `keystat goal minutes 60` or `keystat goal words 1500`.")
        return
    }
    switch status.goal.kind {
    case .activeMinutes: print("Daily goal  \(status.goal.target) minutes of active typing")
    case .words: print("Daily goal  \(status.goal.target) correct words in sentences (code does not count)")
    }
    print("Today       \(status.progressText)\(status.isMet ? ": met" : "")")
    print("Streak      \(status.streak == 0 ? "none yet" : "\(status.streak) \(status.streak == 1 ? "day" : "days")")\(status.streak > 0 && !status.isMet ? " (through yesterday; today is not met yet)" : "")")
}

func breaksCommand() throws {
    let allowed = BreakTracker.allowedMinutes
    let usage = "Usage: keystat breaks [<minutes> | off]\nMinutes is a whole number from \(allowed.lowerBound) to \(allowed.upperBound)."
    let store = try openStore(mustExist: false)
    if let choice = arguments.first {
        guard arguments.count == 1 else { throw CLIError(message: usage, code: 2) }
        var minutes: Int?
        if choice != "off" {
            guard let value = Int(choice), allowed.contains(value) else { throw CLIError(message: usage, code: 2) }
            minutes = value
        }
        try store.updateSettings { $0.breakAfterMinutes = minutes }
        Store.notifySettingsChanged()
        // The agent asks macOS for permission to notify when this is turned on; give it a moment to report back.
        if minutes != nil, agentIsAlive(try store.loadAgentState()) { Thread.sleep(forTimeInterval: 1.5) }
    }
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let warning = breakWarning(settings, state, alive: alive)
    if json {
        try emit([
            "break_after_minutes": settings.breakAfterMinutes ?? NSNull(),
            "status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "agent_running": alive, "warning": warning ?? NSNull(),
        ] as [String: Any])
    } else {
        print("Break reminders: \(breakLine(settings, state, alive: alive))")
        if settings.breakAfterMinutes != nil {
            print("A working session is keyboard use with no gap over 5 minutes; the reminder repeats after each further full stretch.")
        }
    }
    if let warning, !json { warn(warning) }
}

func reportCommand() throws {
    let store = try openStore(mustExist: true)
    let report = try store.weeklyReport(settings: try store.loadSettings())
    if json {
        func metric(_ m: WeeklyReport.Metric, places: Int = 1) -> [String: Any] {
            ["value": round(m.value, places), "previous": round(m.previous, places), "change": round(m.change, places)]
        }
        try emit([
            "from": report.week.from, "to": report.week.to,
            "previous_from": report.previousWeek.from, "previous_to": report.previousWeek.to,
            "has_data": report.hasData,
            "active_seconds": metric(report.activeSeconds),
            "sentence_net_wpm": metric(report.sentenceNetWPM),
            "code_lines_per_minute": metric(report.codeLinesPerMinute, places: 2),
            "accuracy": metric(report.accuracy, places: 4),
            "median_burst_net_wpm": metric(report.medianBurstNetWPM),
            "best_day": report.bestDay.map {
                ["day": $0.day, "speed": round($0.speed), "unit": $0.isCode ? "lines_per_minute" : "net_wpm"] as [String: Any]
            } ?? NSNull(),
            "peak_hours": report.peak.map {
                ["start_hour": $0.startHour, "end_hour": $0.endHour, "net_wpm": round($0.netWPM), "uplift": round($0.uplift, 3)] as [String: Any]
            } ?? NSNull(),
            "costliest_pair": report.costliestPair.map {
                ["bigram": $0.bigram, "count": $0.count, "errors": $0.errors, "cost_seconds": round($0.costSeconds)] as [String: Any]
            } ?? NSNull(),
            "tip": report.tip?.text ?? NSNull(),
        ] as [String: Any])
        return
    }
    print("Last week · \(report.week.from) to \(report.week.to) (Monday to Sunday)")
    guard report.hasData else {
        print("  No typing recorded in that week.")
        return
    }
    for line in ReportText.lines(report) { print("  \(pad(line.label, 16)) \(line.value)") }
    print("\nTip")
    print("  \(report.tip?.text ?? "None this week: accuracy held, no letter pair cost over 30 seconds, and no peak window stands out.")")
}

func week() throws {
    let store = try openStore(mustExist: true)
    let range = DayRange.last(7)
    let totals = try store.totals(in: range)
    let byDay = try store.totalsByDay(in: range)
    let byMode = try store.totalsByMode(in: range)
    let rules = try store.loadSettings().rules
    // Words per minute is a figure for sentences: peak hours and the daily speed leave code out.
    let sentenceModes = rules.modeIDs(rule: .dictionary)
    let sentencesByDay = Dictionary(uniqueKeysWithValues: try store.totalsByDay(in: range, modes: sentenceModes).map { ($0.day, $0.totals) })
    let month = DayRange.last(30)
    let days = try store.daysWithData(in: month, modes: sentenceModes)
    let peak = Insights.peakWindow(byHour: try store.totalsByHour(in: month, modes: sentenceModes), daysWithData: days)
    let bigrams = try store.bigrams(in: range).filter { $0.stat.count >= 5 && $0.stat.errors > 0 }.prefix(3)
    let blind = try store.blindByHolder(in: range)

    if json {
        var object = summary(totals)
        object.merge(splitJSON(byMode, rules)) { _, new in new }
        object.merge(blindJSON(blind)) { _, new in new }
        object["from"] = range.from
        object["to"] = range.to
        object["days"] = byDay.map { entry -> [String: Any] in
            var day = summary(entry.totals)
            day["day"] = entry.day
            return day
        }
        object["peak_hours"] = peak.map {
            ["start_hour": $0.startHour, "end_hour": $0.endHour, "net_wpm": round($0.netWPM), "uplift": round($0.uplift, 3)] as [String: Any]
        } ?? NSNull()
        object["peak_hours_days_of_data"] = days
        object["top_error_bigrams"] = bigrams.map {
            ["bigram": $0.bigram, "count": $0.stat.count, "errors": $0.stat.errors, "cost_seconds": round($0.stat.costSeconds)] as [String: Any]
        }
        try addAllMacs(&object, store, range, own: byMode, rules)
        try emit(object)
        return
    }
    print("Last 7 days · \(range.from) to \(range.to)")
    if totals.isEmpty {
        print("  No typing recorded in this period.")
        printSessionAndBlind(totals, blind)
        try printAllMacs(store, range, own: byMode, rules)
        return
    }
    print(headline(totals, byMode, rules))
    printSessionAndBlind(totals, blind)
    print("\nBy day (speed in sentences, accuracy and active time over everything)")
    for entry in byDay {
        print("  \(entry.day)  \(pad(Format.wpm(sentencesByDay[entry.day]?.netWPM) + " wpm", 9)) \(pad(Format.percent(entry.totals.accuracy), 7)) \(Format.duration(entry.totals.activeSeconds))")
    }
    printModes(byMode, rules)
    print("\nPeak hours for sentences")
    if let peak {
        print("  \(Int((peak.uplift * 100).rounded()))% faster between \(Format.hour(peak.startHour)) and \(Format.hour(peak.endHour)) (\(Format.wpm(peak.netWPM)) wpm against \(Format.wpm(peak.overallNetWPM)))")
    } else if days < Insights.peakMinimumDays {
        print("  Needs \(Insights.peakMinimumDays) days of typing sentences; \(days) so far.")
    } else {
        print("  No two-hour window stands out.")
    }
    print("\nCostliest letter pairs")
    if bigrams.isEmpty { print("  None with enough data yet.") }
    for row in bigrams {
        print("  \(row.bigram)  \(row.stat.errors) errors in \(row.stat.count) (\(Format.percent(row.stat.errorRate))), \(Format.duration(row.stat.costSeconds)) lost")
    }
    try printAllMacs(store, range, own: byMode, rules)
}

func pauseCommand() throws {
    var duration: TimeInterval?
    if let text = arguments.first {
        guard let parsed = Format.parseDuration(text) else {
            throw CLIError(message: "Can't read \"\(text)\" as a duration. Examples: 30m, 1h, 2h30m.", code: 2)
        }
        duration = parsed
    }
    let store = try openStore(mustExist: false)
    let settings = try store.updateSettings { $0.pause(for: duration) }
    Store.notifySettingsChanged()
    if json {
        try emit(["paused": true, "until": settings.pauseEnds.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull()] as [String: Any])
    } else {
        print(settings.pauseEnds.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))." } ?? "Paused until you run `keystat resume`.")
    }
    try noteIfAgentDown(store)
}

func resumeCommand() throws {
    let store = try openStore(mustExist: false)
    try store.updateSettings { $0.resume() }
    Store.notifySettingsChanged()
    if json { try emit(["paused": false]) } else { print("Resumed.") }
    try noteIfAgentDown(store)
}

func login() throws {
    let store = try openStore(mustExist: false)
    if let choice = arguments.first {
        guard choice == "on" || choice == "off" else {
            throw CLIError(message: "Usage: keystat login [on|off]", code: 2)
        }
        try store.updateSettings { $0.launchAtLogin = choice == "on" }
        Store.notifySettingsChanged()
        // The agent owns the login item; give it a moment to apply the change and report back.
        if agentIsAlive(try store.loadAgentState()) { Thread.sleep(forTimeInterval: 1.5) }
    }
    let wanted = try store.loadSettings().launchAtLogin
    let state = try store.loadAgentState()
    let reported = agentIsAlive(state) ? (state?.loginItemStatus ?? "unknown") : "unknown: the agent is not running"
    if json {
        try emit(["wanted": wanted, "status": reported, "last_error": state?.lastError ?? NSNull()] as [String: Any])
    } else {
        print("Start at login: \(wanted ? "on" : "off") (macOS reports: \(reported))")
        if wanted, reported != "enabled" {
            warn("Start at login is NOT working." + (state?.lastError.map { " \($0)" } ?? ""))
        }
    }
}

/// What the editor extension reported, per language. Reads anything new from the spool first.
func editorCommand() throws {
    let days = try option("--days").map { text -> Int in
        guard let value = Int(text), value > 0 else { throw CLIError(message: "--days needs a positive number.", code: 2) }
        return value
    } ?? 7
    let store = try openStore(mustExist: false)
    let ingested = try SpoolIngester(store: store).ingest()
    let range = DayRange.last(days)
    let stats = try store.editorStats(in: range)
    if json {
        try emit([
            "from": range.from, "to": range.to, "records_read_now": ingested.records, "lines_rejected_now": ingested.rejected,
            "languages": stats.map { s -> [String: Any] in
                ["language": s.language, "typed": s.typed, "inserted_not_typed": s.other, "typed_share": round(s.typedShare, 4),
                 "deleted": s.deleted, "undo": s.undo, "composed": s.composed,
                 "errors_appeared": s.errorsAppeared, "errors_cleared": s.errorsCleared,
                 "warnings_appeared": s.warningsAppeared, "warnings_cleared": s.warningsCleared]
            },
        ] as [String: Any])
        return
    }
    print("In your editor · \(range.from) to \(range.to)")
    if ingested.rejected > 0 { warn("Warning: \(ingested.rejected) spool lines were not valid records and were skipped.") }
    guard !stats.isEmpty else {
        print("  Nothing from the editor extension in this period.")
        print("  It is in editor-extension/ in the Keystat repository; see its README to install it.")
        return
    }
    print("  \(pad("Language", 16)) \(pad("Typed", 9)) \(pad("Not typed", 11)) \(pad("You typed", 11)) \(pad("Errors +/-", 12)) Warnings +/-")
    for s in stats {
        print("  \(pad(s.language, 16)) \(pad(String(s.typed), 9)) \(pad(String(s.other), 11)) \(pad(Format.percent(s.typedShare, digits: 0), 11)) \(pad("\(s.errorsAppeared) / \(s.errorsCleared)", 12)) \(s.warningsAppeared) / \(s.warningsCleared)")
    }
    print("\n  Typed: key presses in code files. Not typed: characters that arrived by paste, completion,")
    print("  snippet, formatter or an agent; the editor cannot say which. Errors +/-: errors that appeared")
    print("  and cleared in files while you were typing in them, as net changes between pauses.")
}

func modes() throws {
    let store = try openStore(mustExist: false)
    switch arguments.first {
    case nil:
        let rules = try store.loadSettings().rules
        if json {
            try emit([
                "modes": rules.allModes.map { ["id": $0.id, "name": $0.name, "word_rule": $0.wordRule.rawValue] },
                "overrides": rules.overrides, "excluded": rules.excluded.sorted(),
                "defaults": Dictionary(uniqueKeysWithValues: ModeRules.defaultApps.map { ($0.0.id, $0.1) }),
                "default_excluded": ModeRules.defaultExcluded,
            ] as [String: Any])
            return
        }
        print("Your rules")
        if rules.overrides.isEmpty && rules.excluded.isEmpty { print("  none") }
        for (app, mode) in rules.overrides.sorted(by: { $0.key < $1.key }) { print("  \(pad(app, 40)) \(modeName(mode, rules))") }
        for app in rules.excluded.sorted() { print("  \(pad(app, 40)) excluded") }
        print("\nDefaults (bundle identifiers; * matches any ending)")
        for (mode, patterns) in ModeRules.defaultApps { print("  \(pad(mode.name, 9)) \(patterns.joined(separator: ", "))") }
        print("  \(pad("Excluded", 9)) \(ModeRules.defaultExcluded.joined(separator: ", "))")
        print("  Any other app is measured as Other.")
        if !rules.customModes.isEmpty {
            print("\nCustom modes: " + rules.customModes.map { "\($0.name) (\($0.id), \($0.wordRule.rawValue) rule)" }.joined(separator: ", "))
        }
    case "set":
        guard arguments.count == 3 else { throw CLIError(message: "Usage: keystat modes set <app> <mode>", code: 2) }
        let app = try resolveApp(arguments[1])
        let rules = try store.loadSettings().rules
        guard let mode = rules.allModes.first(where: { $0.id == arguments[2].lowercased() || $0.name.lowercased() == arguments[2].lowercased() }) else {
            throw CLIError(message: "No mode \"\(arguments[2])\". Modes: \(rules.allModes.map(\.id).joined(separator: ", ")).", code: 2)
        }
        try store.updateSettings { $0.rules.assign(bundleID: app.bundleID, to: mode) }
        Store.notifySettingsChanged()
        if json { try emit(["app": app.bundleID, "mode": mode.id]) } else { print("\(app.name) (\(app.bundleID)) is now measured as \(mode.name).") }
    case "reset":
        guard arguments.count == 2 else { throw CLIError(message: "Usage: keystat modes reset <app>", code: 2) }
        let app = try resolveApp(arguments[1])
        try store.updateSettings { $0.rules.reset(bundleID: app.bundleID) }
        Store.notifySettingsChanged()
        if json { try emit(["app": app.bundleID, "reset": true]) } else { print("\(app.name) (\(app.bundleID)) is back on the default rule.") }
    case "add":
        guard arguments.count == 2 else { throw CLIError(message: "Usage: keystat modes add <name> [--token]", code: 2) }
        var added: Mode?
        try store.updateSettings { added = $0.rules.addCustomMode(name: arguments[1], wordRule: tokenRule ? .token : .dictionary) }
        guard let added else { throw CLIError(message: "A mode with that name already exists, or the name has no letters.") }
        Store.notifySettingsChanged()
        if json { try emit(["id": added.id, "name": added.name, "word_rule": added.wordRule.rawValue]) } else { print("Added mode \(added.name) (\(added.id)). Assign apps with `keystat modes set <app> \(added.id)`.") }
    default:
        throw CLIError(message: "Usage: keystat modes [set <app> <mode> | reset <app> | add <name> [--token]]", code: 2)
    }
}

func exclude() throws {
    let store = try openStore(mustExist: false)
    guard let argument = arguments.first else {
        let rules = try store.loadSettings().rules
        if json {
            try emit(["excluded": rules.excluded.sorted(), "default_excluded": ModeRules.defaultExcluded] as [String: Any])
        } else {
            print("Excluded by you: " + (rules.excluded.isEmpty ? "none" : rules.excluded.sorted().joined(separator: ", ")))
            print("Excluded by default: " + ModeRules.defaultExcluded.joined(separator: ", "))
        }
        return
    }
    let app = try resolveApp(argument)
    try store.updateSettings { $0.rules.exclude(bundleID: app.bundleID) }
    Store.notifySettingsChanged()
    if json { try emit(["app": app.bundleID, "excluded": true]) } else { print("\(app.name) (\(app.bundleID)) is excluded: nothing is recorded while it is in front.") }
    try noteIfAgentDown(store)
}

func export() throws {
    let asCSV = !json
    _ = flag("--csv")
    let days = try option("--days").map { text -> Int in
        guard let value = Int(text), value > 0 else { throw CLIError(message: "--days needs a positive number.", code: 2) }
        return value
    } ?? 3650
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    var header: [String]
    var rows: [[Any]]
    switch arguments.first ?? "hourly" {
    case "hourly":
        header = ["day", "hour", "mode", "active_seconds", "session_seconds", "chars", "deleted", "words", "clean_words", "clean_chars", "nav_keys",
                  "shortcut_keys", "nav_seconds", "correction_seconds", "net_wpm", "gross_wpm", "accuracy"]
        rows = try store.hourlyRows(in: range).map { row in
            let t = row.totals
            return [row.key.day, row.key.hour, row.key.modeID, round(t.activeSeconds, 3), round(t.sessionSeconds, 3), t.chars, t.deleted, t.words,
                    t.cleanWords, t.cleanChars, t.navKeys, t.shortcutKeys, round(t.navSeconds, 3), round(t.correctionSeconds, 3),
                    round(t.netWPM), round(t.grossWPM), round(t.accuracy, 4)]
        }
    case "keys":
        header = ["key_code", "char", "presses", "errors", "error_rate", "cost_seconds"]
        rows = try store.keyStats(in: range).map {
            [Int($0.keyCode), Format.keyLabel($0.char), $0.stat.presses, $0.stat.errors, round($0.stat.errorRate, 4), round($0.stat.costSeconds, 3)]
        }
    case "bigrams":
        header = ["bigram", "count", "errors", "error_rate", "cost_seconds", "mean_interval_seconds"]
        rows = try store.bigrams(in: range).map {
            [$0.bigram, $0.stat.count, $0.stat.errors, round($0.stat.errorRate, 4), round($0.stat.costSeconds, 3), round($0.stat.meanInterval, 4)]
        }
    case let other:
        throw CLIError(message: "Can't export \"\(other)\". Choose hourly, keys or bigrams.", code: 2)
    }
    if asCSV {
        func cell(_ value: Any) -> String {
            if value is NSNull { return "" }
            let text = "\(value)"
            return text.contains(where: { ",\"\n".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        print(header.joined(separator: ","))
        for row in rows { print(row.map(cell).joined(separator: ",")) }
    } else {
        try emit(rows.map { Dictionary(uniqueKeysWithValues: zip(header, $0)) })
    }
}

func storeCommand() throws {
    let deleteAll = flag("--delete-all")
    let store = try openStore(mustExist: true)
    if deleteAll {
        guard confirm("Delete every stored count and timing? Settings are kept. This cannot be undone.") else {
            throw CLIError(message: "Nothing deleted.")
        }
        try store.deleteAllData()
        if json { try emit(["deleted": true]) } else { print("All stored data deleted.") }
        return
    }
    let inventory = try store.inventory()
    if json {
        try emit([
            "path": store.url.path, "bytes": store.sizeOnDisk, "rules": PrivacyRules.rules,
            "tables": inventory.map {
                ["table": $0.table, "holds": $0.explanation, "rows": $0.rows, "first_day": $0.firstDay ?? NSNull(), "last_day": $0.lastDay ?? NSNull()] as [String: Any]
            },
        ] as [String: Any])
        return
    }
    print("Database: \(store.url.path) (\(ByteCountFormatter.string(fromByteCount: Int64(store.sizeOnDisk), countStyle: .file)))\n")
    for table in inventory {
        let span = table.rows == 0 ? "empty" : "\(table.rows) rows, \(table.firstDay ?? "") to \(table.lastDay ?? "")"
        print("\(table.title) (\(span))\n  \(table.explanation)\n")
    }
    print("Those tables, plus your settings, are the whole database. No typed text is stored.")
    print("Delete everything with `keystat store --delete-all`.")
}

let inputMonitoringSteps = """
To grant it by hand:
  1. Open System Settings > Privacy & Security > Input Monitoring.
  2. Turn on Keystat in the list.
  3. If Keystat is not in the list, click the + button and choose the Keystat app.
"""

// MARK: - Install helpers

/// Runs a program and returns its exit status and output.
func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error.localizedDescription)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Editors built on VS Code that are installed here, with the command-line tool each ships.
func installedEditors() -> [(name: String, cli: String)] {
    let known: [(String, String, String)] = [
        ("Cursor", "/Applications/Cursor.app/Contents/Resources/app/bin/cursor", "cursor"),
        ("VS Code", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code", "code"),
        ("Windsurf", "/Applications/Windsurf.app/Contents/Resources/app/bin/windsurf", "windsurf"),
        ("VSCodium", "/Applications/VSCodium.app/Contents/Resources/app/bin/codium", "codium"),
    ]
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let searchPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    var found: [(String, String)] = []
    for (name, bundled, command) in known {
        let candidates = [bundled, bundled.replacingOccurrences(of: "/Applications/", with: "\(home)/Applications/")]
            + searchPath.map { "\($0)/\(command)" }
        if let cli = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            found.append((name, cli))
        }
    }
    return found
}

/// The packaged editor extension that ships inside the app.
func bundledExtension(_ app: URL?) -> URL? {
    guard let url = app?.appendingPathComponent("Contents/Resources/keystat-editor.vsix"),
          FileManager.default.fileExists(atPath: url.path) else { return nil }
    return url
}

/// Installs the editor extension into each VS Code-based editor found. Returns what happened per editor.
func installEditorExtension(app: URL?) throws -> [(editor: String, installed: Bool, detail: String)] {
    guard let vsix = bundledExtension(app) else {
        throw CLIError(message: "This build of Keystat does not include the editor extension. Rebuild with `make app` on a Mac that has Node.js, or install editor-extension/ by hand.")
    }
    var results: [(String, Bool, String)] = []
    for editor in installedEditors() {
        var arguments = ["--install-extension", vsix.path, "--force"]
        // Tests point this at a scratch folder so no real editor profile is touched.
        if let scratch = ProcessInfo.processInfo.environment["KEYSTAT_SETUP_EXTENSIONS_DIR"], !scratch.isEmpty {
            arguments = ["--extensions-dir", "\(scratch)/\(editor.name)"] + arguments
        }
        let outcome = run(editor.cli, arguments)
        let lastLine = outcome.output.split(separator: "\n").last.map(String.init) ?? ""
        results.append((editor.name, outcome.status == 0, lastLine))
    }
    return results
}

func extensionCommand() throws {
    let state = try? openStore(mustExist: false).loadAgentState()
    let editors = installedEditors()
    guard !editors.isEmpty else {
        throw CLIError(message: "No VS Code-based editor found (looked for Cursor, VS Code, Windsurf, VSCodium).")
    }
    let results = try installEditorExtension(app: locateApp(state))
    if json {
        try emit(results.map { ["editor": $0.editor, "installed": $0.installed, "detail": $0.detail] as [String: Any] })
    } else {
        for result in results {
            print(result.installed ? "Installed the Keystat extension in \(result.editor)." : "FAILED to install in \(result.editor): \(result.detail)")
        }
        print("Restart the editor, or reload its window, for the extension to start.")
    }
    if results.contains(where: { !$0.installed }) { throw CLIError(message: "The extension did not install everywhere.") }
}

/// Makes `keystat` available as a command by linking it into a folder on the PATH.
/// Returns the link's path, or nil if no suitable folder could be used.
func linkCommand(app: URL) throws -> (link: String, onPath: Bool) {
    let target = app.appendingPathComponent("Contents/MacOS/keystat").path
    let environment = ProcessInfo.processInfo.environment
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let searchPath = Set((environment["PATH"] ?? "").split(separator: ":").map(String.init))
    var folders = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"]
    if let override = environment["KEYSTAT_LINK_DIR"], !override.isEmpty { folders = [override] }
    let manager = FileManager.default

    // Prefer a folder already on the PATH; fall back to ~/.local/bin, creating it.
    let usable = folders.filter { manager.isWritableFile(atPath: $0) }
    guard let folder = usable.first(where: searchPath.contains) ?? usable.first ?? {
        let fallback = folders.last!
        return (try? manager.createDirectory(atPath: fallback, withIntermediateDirectories: true)) != nil ? fallback : nil
    }() else {
        throw CLIError(message: "No writable folder to link the keystat command into. Run it as \(target).")
    }
    let link = "\(folder)/keystat"
    if let existing = try? manager.destinationOfSymbolicLink(atPath: link) {
        if existing == target { return (link, searchPath.contains(folder)) }
        // An older link of ours, pointing at a previous location of the app.
        guard existing.hasSuffix("Keystat.app/Contents/MacOS/keystat") else {
            throw CLIError(message: "\(link) already exists and points somewhere else (\(existing)). Not replacing it.")
        }
        try manager.removeItem(atPath: link)
    } else if manager.fileExists(atPath: link) {
        throw CLIError(message: "\(link) already exists and is not a link to Keystat. Not replacing it.")
    }
    try manager.createSymbolicLink(atPath: link, withDestinationPath: target)
    return (link, searchPath.contains(folder))
}

func linkCommandCLI() throws {
    let state = try? openStore(mustExist: false).loadAgentState()
    guard let app = locateApp(state) else { throw CLIError(message: "Can't find Keystat.app.") }
    let result = try linkCommand(app: app)
    if json {
        try emit(["link": result.link, "on_path": result.onPath] as [String: Any])
    } else {
        print("`keystat` is linked at \(result.link).")
        if !result.onPath { print("That folder is not on your PATH. Add it, or run the command by its full path.") }
    }
}

func setup() throws {
    let store = try openStore(mustExist: false)
    var state = try store.loadAgentState()
    guard let app = locateApp(state) else {
        throw CLIError(message: "Can't find Keystat.app. Build it with `make app`, or install it, then run setup again.")
    }

    print("Keystat measures how you type. Before it starts, these are its rules:\n")
    for (index, rule) in PrivacyRules.rules.enumerated() { print("  \(index + 1). \(rule)") }
    print("")
    guard confirm("Do you agree to Keystat measuring your typing under these rules?") else {
        throw CLIError(message: "Setup stopped. Nothing was changed.")
    }
    try store.updateSettings { if $0.consentedAt == nil { $0.consentedAt = Date() } }
    Store.notifySettingsChanged()

    print("\nStarting \(app.path) …")
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    let launched = DispatchSemaphore(value: 0)
    var launchError: Error?
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
        launchError = error
        launched.signal()
    }
    launched.wait()
    if let launchError { throw CLIError(message: "Could not start Keystat: \(launchError.localizedDescription)") }

    func waitFor(_ seconds: Int, _ condition: (AgentState) -> Bool) throws -> Bool {
        for _ in 0..<seconds * 2 {
            state = try store.loadAgentState()
            if let state, agentIsAlive(state), condition(state) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    guard try waitFor(15, { _ in true }) else {
        throw CLIError(message: "Keystat was launched but its agent did not report in within 15 seconds.")
    }
    if state?.permissionGranted != true {
        print("\n\(PrivacyRules.inputMonitoringReason)")
        print("Opening System Settings → Privacy & Security → Input Monitoring. Turn on Keystat there.")
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        print(inputMonitoringSteps)
        print("Waiting for the permission (up to 5 minutes; Ctrl-C to stop) …")
        guard try waitFor(300, { $0.permissionGranted }) else {
            throw CLIError(message: "Input Monitoring was not granted. Keystat stays in its waiting state; run `keystat setup` again when ready.\n\(inputMonitoringSteps)\nIf you did turn it on, macOS may need Keystat to be quit and reopened.")
        }
    }
    print("Input Monitoring is granted.")

    let before = state?.eventsSeen ?? 0
    print("Type a few keys in any app to confirm capture works (waiting up to 60 seconds) …")
    if try waitFor(60, { $0.eventsSeen > before && $0.tapRunning }) {
        print("Capture is working.")
    } else {
        warn("No key event arrived in 60 seconds. Check `keystat status`: capture is NOT confirmed.")
    }

    try store.updateSettings { $0.launchAtLogin = true }
    Store.notifySettingsChanged()
    if try waitFor(10, { $0.loginItemStatus == "enabled" }) {
        print("Keystat will start at login.")
    } else {
        warn("Start at login is NOT confirmed. Login item status: \(state?.loginItemStatus ?? "unknown").")
    }
    do {
        let link = try linkCommand(app: app)
        print("The `keystat` command is linked at \(link.link)." + (link.onPath ? "" : " That folder is not on your PATH yet."))
    } catch let error as CLIError {
        warn("The `keystat` command was NOT linked: \(error.message)")
    }

    let editors = installedEditors()
    if editors.isEmpty {
        print("No VS Code-based editor found, so the editor extension was not installed.")
    } else if bundledExtension(app) == nil {
        warn("This build does not include the editor extension, so it was NOT installed.")
    } else if confirm("\nInstall the Keystat extension in \(editors.map(\.name).joined(separator: " and "))? It reports the language you type in and error counts, never code.") {
        for result in try installEditorExtension(app: app) {
            if result.installed {
                print("Installed the extension in \(result.editor). Reload its window for it to start.")
            } else {
                warn("The extension did NOT install in \(result.editor): \(result.detail)")
            }
        }
    } else {
        print("Skipped the editor extension. `keystat extension` installs it later.")
    }

    print("\nDesktop widgets are not built yet, so there is none to add.")
    print("Done. Click the Keystat item in the menu bar, or run `keystat today`.")
}

func uninstall() throws {
    let store = try openStore(mustExist: false)
    let state = try store.loadAgentState()
    let app = locateApp(state)
    print("This will quit Keystat, turn off its login item, delete all local data at \(store.url.path),")
    print(app.map { "and move \($0.path) to the Trash." } ?? "and leave the app alone, because it could not be found.")
    guard confirm("Uninstall Keystat?") else { throw CLIError(message: "Nothing removed.") }

    // The agent owns the login item, so ask it to turn that off before it quits.
    if agentIsAlive(state), let state {
        try store.updateSettings { $0.launchAtLogin = false }
        Store.notifySettingsChanged()
        Thread.sleep(forTimeInterval: 1.5)
        let running = NSRunningApplication(processIdentifier: state.pid)
        running?.terminate()
        for _ in 0..<20 where kill(state.pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.25) }
        if kill(state.pid, 0) == 0 { warn("The agent (pid \(state.pid)) did not quit; quit it from the menu bar.") }
    }
    for suffix in ["", "-wal", "-shm"] {
        let path = store.url.path + suffix
        if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
    }
    let directory = store.url.deletingLastPathComponent()
    if directory.path == Store.dataDirectory.path, (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
        try FileManager.default.removeItem(at: directory)
    }
    print("Local data deleted.")
    if let app {
        try FileManager.default.trashItem(at: app, resultingItemURL: nil)
        print("Moved \(app.path) to the Trash.")
    }
    print("To also clear the Input Monitoring entry: tccutil reset ListenEvent app.keystat.Keystat")
}

func openDashboard() throws {
    let state = try? openStore(mustExist: false).loadAgentState()
    if agentIsAlive(state) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("app.keystat.open-dashboard"), object: nil, userInfo: nil, deliverImmediately: true
        )
    } else if let app = locateApp(state) {
        NSWorkspace.shared.open(app)
        Thread.sleep(forTimeInterval: 1)
    } else {
        throw CLIError(message: "Can't find Keystat.app.")
    }
}

let usage = """
keystat: typing stats from real work. Counts and timings only; never what you type.

  keystat setup                 Accept the privacy rules, grant the permission, start at login
  keystat status                Is capture running, current mode, permission state
  keystat today                 Today's net WPM, accuracy, active, session and blind time, split by mode
  keystat week                  7-day summary with peak hours and the costliest letter pairs
  keystat report                Last complete week against the one before, with one tip
  keystat report notify [on|off]  Post that report as a notification once a week, from Monday 09:00
  keystat practice              Letter pairs to practise, and whether practice shows in real work
  keystat card [--out <path>] [--dark]   Write last week's totals as a PNG to share (default keystat-week.png)
  keystat goal                  Daily goal, today's progress and streak
  keystat goal minutes <n>      Aim for n minutes of active typing a day; `words <n>` for correct words; `off` to clear
  keystat breaks [<min>|off]    Remind you to take a break after that many minutes at the keyboard (10 to 180)
  keystat fatigue [on|off]      Nudge you to take a break when typing slows and corrections rise in a session
  keystat pause [duration]      Pause capture, for example: keystat pause 1h
  keystat resume                Resume capture
  keystat keyboards [--days N]  Speed and accuracy per keyboard and keyboard layout
  keystat coach [--days N]      Shortcuts that would replace long runs of arrow keys and deletes in code
  keystat editor [--days N]     Per-language typing and error changes from the editor extension
  keystat extension             Install the editor extension in Cursor, VS Code, Windsurf, VSCodium
  keystat link                  Put the keystat command on your PATH
  keystat login [on|off]        Start Keystat at login; with no argument, show the current state
  keystat modes                 List app-to-mode rules
  keystat modes set <app> <mode>    Measure an app as a mode
  keystat modes reset <app>         Put an app back on its default rule
  keystat modes add <name> [--token]  Add a custom mode
  keystat exclude [app]         Record nothing in an app; with no app, list exclusions
  keystat export [hourly|keys|bigrams] [--csv|--json] [--days N]
  keystat export activitywatch [--days N] [--out <path>]   Hourly totals as an ActivityWatch bucket file
  keystat sync                  Sync totals between your Macs through a folder: folder <path>, name <label>, now, off
  keystat today|week --all-macs Add your other Macs' totals from the sync folder, listed per Mac
  keystat store                 Show exactly what is stored; --delete-all removes it
  keystat open                  Open the dashboard
  keystat board [server <url>|register <handle>|create <name>|join <code>|leave <code>|preview|push|hide on|off|delete-me]
                                Opt-in leaderboards; with no argument, show your rankings
  keystat uninstall             Remove the app, its login item and all local data

  Every command accepts --json. Add --yes to skip confirmation prompts.

Not built yet: keystat update.
"""

let tokenRule = flag("--token")
let command = arguments.isEmpty ? "help" : arguments.removeFirst()

do {
    switch command {
    case "status": exit(try status())
    case "today": try today()
    case "week": try week()
    case "goal": try goalCommand()
    case "breaks": try breaksCommand()
    case "fatigue": try fatigueCommand()
    case "report": if arguments.first == "notify" { try reportNotifyCommand() } else { try reportCommand() }
    case "practice": try practiceCommand()
    case "card": try cardCommand()
    case "sync": try syncCommand()
    case "pause": try pauseCommand()
    case "resume": try resumeCommand()
    case "login": try login()
    case "extension": try extensionCommand()
    case "link": try linkCommandCLI()
    case "editor": try editorCommand()
    case "keyboards": try keyboardsCommand()
    case "coach": try coachCommand()
    case "modes": try modes()
    case "exclude": try exclude()
    case "export" where arguments.first == "activitywatch": try exportActivityWatchCommand()
    case "export": try export()
    case "store": try storeCommand()
    case "setup": try setup()
    case "uninstall": try uninstall()
    case "open": try openDashboard()
    case "board": exit(try boardCommand())
    case "update":
        throw CLIError(message: "`keystat update` is not built yet: there is no published release or Homebrew cask to update from.", code: 3)
    case "help", "--help", "-h":
        print(usage)
    default:
        warn("Unknown command \"\(command)\".\n")
        warn(usage)
        exit(2)
    }
} catch let error as CLIError {
    warn("keystat: \(error.message)")
    exit(error.code)
} catch {
    warn("keystat: \(error)")
    exit(1)
}
