import XCTest
import KeystatCore
@testable import KeystatStore

final class StoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() throws -> Store {
        try Store(url: directory.appendingPathComponent("test.sqlite"))
    }

    private func deltas(day: String = "2026-12-08", hour: Int = 10, mode: String = "prose") -> PendingDeltas {
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = 60
        t.chars = 300
        t.deleted = 15
        t.words = 55
        t.cleanWords = 50
        t.cleanChars = 250
        t.wrongChars = 35
        t.wrongWords = 5
        t.navKeys = 4
        t.shortcutKeys = 2
        t.navSeconds = 1.5
        t.correctionSeconds = 6
        t.ikiCount = 299
        t.ikiSum = 60
        t.ikiSumSq = 14
        t.sessionSeconds = 90
        d.hourly[HourKey(day: day, hour: hour, modeID: mode)] = t
        d.keys[KeyStatKey(day: day, modeID: mode, keyCode: 17, char: "t")] = KeyStat(presses: 30, errors: 3, costSeconds: 2)
        d.bigrams[BigramKey(day: day, bigram: "th")] = BigramStat(count: 20, errors: 2, costSeconds: 1.5, intervalSeconds: 3)
        d.bursts.append(BurstRecord(
            start: Date(timeIntervalSince1970: 1_800_000_000), day: day, duration: 60, modeID: mode,
            chars: 300, deleted: 15, words: 55, cleanWords: 50, cleanChars: 250, wrongChars: 35, wrongWords: 5
        ))
        var board = Totals()
        board.activeSeconds = 60
        board.chars = 300
        board.deleted = 15
        board.words = 55
        board.cleanWords = 50
        board.cleanChars = 250
        board.lines = 3
        d.keyboards[KeyboardStatKey(day: day, keyboard: "Built-in", layout: InputLayout(id: "com.apple.keylayout.US", name: "U.S."))] = board
        return d
    }

    private let day = DayRange(from: "2026-12-08", to: "2026-12-08")

    func testSaveAddsToExistingRows() throws {
        let store = try makeStore()
        try store.save(deltas())
        try store.save(deltas())
        let totals = try store.totals(in: day)
        XCTAssertEqual(totals.activeSeconds, 120)
        XCTAssertEqual(totals.chars, 600)
        XCTAssertEqual(totals.cleanWords, 100)
        XCTAssertEqual(totals.cleanChars, 500)
        XCTAssertEqual(totals.sessionSeconds, 180)
        XCTAssertEqual(totals.ikiSumSq, 28)
        XCTAssertEqual(totals.netWPM!, 50, accuracy: 1e-9, "110 words, 10 of them left misspelt, over 2 minutes")
        XCTAssertEqual(totals.wrongChars, 70)
        XCTAssertEqual(totals.wrongWords, 10)
        XCTAssertEqual(totals.accuracy!, 0.95, accuracy: 1e-9)

        let keys = try store.keyStats(in: day)
        XCTAssertEqual(keys, [KeyStatRow(keyCode: 17, char: "t", stat: KeyStat(presses: 60, errors: 6, costSeconds: 4))])
        let bigrams = try store.bigrams(in: day)
        XCTAssertEqual(bigrams.first?.stat.count, 40)
        let bursts = try store.bursts(in: day)
        XCTAssertEqual(bursts.count, 2)
        XCTAssertEqual(bursts.first?.cleanChars, 250)
        XCTAssertEqual(bursts.first?.netWPM ?? 0, 50, accuracy: 1e-9)
    }

    func testEveryTotalsFieldRoundTrips() throws {
        let store = try makeStore()
        let d = deltas()
        try store.save(d)
        XCTAssertEqual(try store.totals(in: day), d.hourly.values.first)
    }

    func testGroupingAndFilters() throws {
        let store = try makeStore()
        try store.save(deltas(day: "2026-12-07", hour: 9, mode: "coding"))
        try store.save(deltas(day: "2026-12-08", hour: 10, mode: "prose"))
        try store.save(deltas(day: "2026-12-08", hour: 11, mode: "coding"))
        let week = DayRange(from: "2026-12-02", to: "2026-12-08")

        XCTAssertEqual(try store.totals(in: week).chars, 900)
        XCTAssertEqual(try store.totals(in: day).chars, 600)
        XCTAssertEqual(try store.totals(in: week, mode: "coding").chars, 600)
        XCTAssertEqual(try store.totalsByMode(in: week).mapValues(\.chars), ["coding": 600, "prose": 300])
        XCTAssertEqual(try store.totalsByDay(in: week).map(\.day), ["2026-12-07", "2026-12-08"])
        XCTAssertEqual(try store.totalsByHour(in: week).keys.sorted(), [9, 10, 11])
        XCTAssertEqual(try store.daysWithData(in: week), 2)
        XCTAssertEqual(try store.bursts(in: week, mode: "prose").count, 1)
        XCTAssertEqual(try store.totals(in: DayRange(from: "2025-01-01", to: "2025-01-02")), .zero)
    }

    func testAListOfModesLimitsDaysHoursAndBursts() throws {
        let store = try makeStore()
        try store.save(deltas(day: "2026-12-07", hour: 9, mode: "coding"))
        try store.save(deltas(day: "2026-12-08", hour: 10, mode: "prose"))
        try store.save(deltas(day: "2026-12-08", hour: 10, mode: "chat"))
        try store.save(deltas(day: "2026-12-08", hour: 11, mode: "terminal"))
        let week = DayRange(from: "2026-12-02", to: "2026-12-08")
        let sentences = ModeRules().modeIDs(rule: .dictionary)
        XCTAssertEqual(Set(sentences), ["prose", "prompting", "chat", "browser", "other"])

        let byDay = try store.totalsByDay(in: week, modes: sentences)
        XCTAssertEqual(byDay.map(\.day), ["2026-12-08"], "a day with only code has no sentence row")
        XCTAssertEqual(byDay.first?.totals.chars, 600)
        XCTAssertEqual(try store.totalsByHour(in: week, modes: sentences).mapValues(\.chars), [10: 600])
        XCTAssertEqual(try store.bursts(in: week, modes: sentences).map(\.modeID).sorted(), ["chat", "prose"])
        XCTAssertEqual(try store.daysWithData(in: week, modes: sentences), 1)
        XCTAssertEqual(try store.daysWithData(in: week), 2)

        // A single mode wins over the list; an empty list matches nothing; no list means every mode.
        XCTAssertEqual(try store.totalsByDay(in: week, mode: "coding", modes: sentences).map(\.day), ["2026-12-07"])
        XCTAssertEqual(try store.bursts(in: week, mode: "coding", modes: sentences).count, 1)
        XCTAssertEqual(try store.totalsByHour(in: week, modes: []).count, 0)
        XCTAssertEqual(try store.bursts(in: week, modes: []).count, 0)
        XCTAssertEqual(try store.totalsByDay(in: week, modes: []).count, 0)
        XCTAssertEqual(try store.bursts(in: week).count, 4)
    }

    func testSentenceSpeedIsNotDilutedByCode() throws {
        let store = try makeStore()
        // An hour of prose at 50 wpm net, and as much active time of code with no clean words.
        try store.save(deltas(mode: "prose"))
        var code = PendingDeltas()
        var t = Totals()
        t.activeSeconds = 60
        t.chars = 200
        t.lines = 12
        code.hourly[HourKey(day: "2026-12-08", hour: 10, modeID: "coding")] = t
        try store.save(code)

        let sentences = ModeRules().modeIDs(rule: .dictionary)
        XCTAssertEqual(try store.totalsByHour(in: day)[10]?.netWPM ?? 0, 25, accuracy: 1e-9, "all modes together halve it")
        XCTAssertEqual(try store.totalsByHour(in: day, modes: sentences)[10]?.netWPM ?? 0, 50, accuracy: 1e-9)
        XCTAssertEqual(try store.totalsByDay(in: day, modes: sentences).first?.totals.netWPM ?? 0, 50, accuracy: 1e-9)
        XCTAssertEqual(try store.totalsByDay(in: day, mode: "coding").first?.totals.linesPerMinute ?? 0, 12, accuracy: 1e-9)
    }

    func testSettingsRoundTripAndAreSharedBetweenConnections() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.loadSettings(), UserSettings())
        try store.updateSettings {
            $0.gapThreshold = 5
            $0.rules.exclude(bundleID: "com.example.Bank")
        }
        let other = try makeStore()
        let loaded = try other.loadSettings()
        XCTAssertEqual(loaded.gapThreshold, 5)
        XCTAssertEqual(loaded.rules.resolve(bundleID: "com.example.bank"), .excluded)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Saves one hour of typing: `words` clean words over `minutes` active minutes.
    private func saveDay(_ store: Store, _ day: String, mode: String, minutes: Double, words: Int, deleted: Int = 50, lines: Int = 0) throws {
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = minutes * 60
        t.chars = 1000
        t.deleted = deleted
        t.words = words
        t.cleanWords = words
        t.cleanChars = words * 5
        // Net speed is characters kept and not misspelt; make the row come out at `words` per minute.
        t.lines = lines
        d.hourly[HourKey(day: day, hour: 10, modeID: mode)] = t
        try store.save(d)
    }

    func testGoalStatusReadsProgressAndStreakFromStoredDays() throws {
        let store = try makeStore()
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))!
        var settings = UserSettings()
        XCTAssertNil(try store.goalStatus(settings: settings, now: now, calendar: utc), "no goal set")

        try saveDay(store, "2026-12-06", mode: "prose", minutes: 70, words: 2000)   // then a gap on the 7th
        try saveDay(store, "2026-12-08", mode: "prose", minutes: 40, words: 900)
        try saveDay(store, "2026-12-08", mode: "coding", minutes: 25, words: 5000)
        try saveDay(store, "2026-12-09", mode: "chat", minutes: 20, words: 400)

        settings.dailyGoal = DailyGoal(kind: .activeMinutes, target: 60)
        XCTAssertEqual(try store.goalStatus(settings: settings, now: now, calendar: utc),
                       GoalStatus(goal: settings.dailyGoal!, progress: 20, streak: 1), "65 minutes over two modes on the 8th")
        // Words leave code out: the 8th has 900 words in sentences, not 5900.
        settings.dailyGoal = DailyGoal(kind: .words, target: 1000)
        XCTAssertEqual(try store.goalStatus(settings: settings, now: now, calendar: utc),
                       GoalStatus(goal: settings.dailyGoal!, progress: 400, streak: 0))
        settings.dailyGoal = DailyGoal(kind: .words, target: 400)
        XCTAssertEqual(try store.goalStatus(settings: settings, now: now, calendar: utc)?.streak, 2)
    }

    func testGoalAndBreakSettingsRoundTripThroughTheStore() throws {
        let store = try makeStore()
        try store.updateSettings {
            $0.dailyGoal = DailyGoal(kind: .words, target: 1500)
            $0.breakAfterMinutes = 50
        }
        let loaded = try makeStore().loadSettings()
        XCTAssertEqual(loaded.dailyGoal, DailyGoal(kind: .words, target: 1500))
        XCTAssertEqual(loaded.breakAfterMinutes, 50)
        var state = AgentState(pid: 42, startedAt: Date(timeIntervalSince1970: 1_800_000_000), appPath: "/Applications/Keystat.app")
        state.breakReminderStatus = "denied: turn on notifications"
        try store.saveAgentState(state)
        XCTAssertEqual(try store.loadAgentState()?.breakReminderStatus, "denied: turn on notifications")
    }

    func testWeeklyReportReadsTheLastCompleteWeekAndTheOneBefore() throws {
        let store = try makeStore()
        // Wednesday 9 December 2026: the report covers 30 November to 6 December.
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))!
        try saveDay(store, "2026-11-24", mode: "prose", minutes: 30, words: 1500, deleted: 30)              // week before: 50 wpm, 97%
        try saveDay(store, "2026-12-01", mode: "prose", minutes: 20, words: 1200, deleted: 60)              // 60 wpm
        try saveDay(store, "2026-12-01", mode: "coding", minutes: 10, words: 9999, deleted: 60, lines: 40)
        try saveDay(store, "2026-12-03", mode: "chat", minutes: 20, words: 800, deleted: 60)                // 40 wpm
        try saveDay(store, "2026-12-08", mode: "prose", minutes: 60, words: 6000)                           // this week: left out
        var d = PendingDeltas()
        d.bigrams[BigramKey(day: "2026-12-02", bigram: "th")] = BigramStat(count: 50, errors: 5, costSeconds: 12, intervalSeconds: 3)
        d.bigrams[BigramKey(day: "2026-12-08", bigram: "ou")] = BigramStat(count: 50, errors: 9, costSeconds: 99, intervalSeconds: 3)
        try store.save(d)

        let report = try store.weeklyReport(settings: UserSettings(), now: now, calendar: utc)
        XCTAssertEqual(report.week, DayRange(from: "2026-11-30", to: "2026-12-06"))
        XCTAssertEqual(report.previousWeek, DayRange(from: "2026-11-23", to: "2026-11-29"))
        XCTAssertEqual(report.activeSeconds.value!, 50 * 60, accuracy: 1e-6)
        XCTAssertEqual(report.activeSeconds.previous!, 30 * 60, accuracy: 1e-6)
        XCTAssertEqual(report.sentenceNetWPM.value!, 50, accuracy: 1e-6, "2000 clean words over 40 minutes; code left out")
        XCTAssertEqual(report.sentenceNetWPM.change!, 0, accuracy: 1e-6)
        XCTAssertEqual(report.codeLinesPerMinute.value!, 4, accuracy: 1e-6)
        XCTAssertNil(report.codeLinesPerMinute.previous)
        XCTAssertEqual(report.accuracy.value!, 0.94, accuracy: 1e-4)
        XCTAssertEqual(report.bestDay?.day, "2026-12-01")
        XCTAssertEqual(report.costliestPair?.bigram, "th", "the pair typed this week is not last week's")
        XCTAssertNil(report.peak, "two days of sentences is not enough for peak hours")
        guard case .accuracyFell(let points)? = report.tip else { return XCTFail("accuracy fell 3 points, got \(String(describing: report.tip))") }
        XCTAssertEqual(points, 3, accuracy: 1e-6)
    }

    func testAgentState() throws {
        let store = try makeStore()
        XCTAssertNil(try store.loadAgentState())
        var state = AgentState(pid: 42, startedAt: Date(timeIntervalSince1970: 1_800_000_000), appPath: "/Applications/Keystat.app")
        state.permissionGranted = true
        state.modeID = "coding"
        state.secureInputActive = true
        state.secureInputHolder = "com.apple.Terminal"
        try store.saveAgentState(state)
        XCTAssertEqual(try store.loadAgentState(), state)
    }

    /// An agent built before the holder was recorded writes state without it; newer tools must still read it.
    func testAgentStateWithoutASecureInputHolderStillDecodes() throws {
        var state = AgentState(pid: 42, startedAt: Date(timeIntervalSince1970: 1_800_000_000), appPath: "/Applications/Keystat.app")
        state.secureInputActive = true
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertNil(object["secureInputHolder"], "nil is left out when encoding")
        object["secureInputHolder"] = "x.y"
        object.removeValue(forKey: "secureInputHolder")
        let decoded = try JSONDecoder().decode(AgentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.secureInputHolder)
        XCTAssertTrue(decoded.secureInputActive)
    }

    /// An agent built before the editor extension was reported writes state without the field.
    func testAgentStateWithoutAnEditorExtensionStillDecodes() throws {
        var state = AgentState(pid: 42, startedAt: Date(timeIntervalSince1970: 1_800_000_000), appPath: "/Applications/Keystat.app")
        state.modeID = "coding"
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertNil(object["editorExtension"], "nil is left out when encoding")
        let old = try JSONDecoder().decode(AgentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.editorExtension)
        XCTAssertEqual(old.modeID, "coding")

        object["editorExtension"] = "python"
        let new = try JSONDecoder().decode(AgentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(new.editorExtension, "python")

        let store = try makeStore()
        state.editorExtension = "connected"
        try store.saveAgentState(state)
        XCTAssertEqual(try store.loadAgentState()?.editorExtension, "connected")
    }

    func testInventorySampleAndDeleteAll() throws {
        let store = try makeStore()
        try store.save(deltas())
        try store.updateSettings { $0.gapThreshold = 4 }

        try store.addBlindTime(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal", seconds: 12)

        let inventory = try store.inventory()
        XCTAssertEqual(inventory.map(\.table), ["hourly", "key_stats", "bigram_stats", "bursts", "blind", "editor_stats", "keyboard_stats", "practice", "synced_hourly"])
        XCTAssertEqual(inventory.map(\.rows), [1, 1, 1, 1, 1, 0, 1, 0, 0])
        XCTAssertEqual(inventory[0].firstDay, "2026-12-08")
        XCTAssertEqual(inventory[4].lastDay, "2026-12-08")

        let blind = try store.sample(table: "blind")
        XCTAssertEqual(blind.columns, ["day", "hour", "holder", "seconds"])
        XCTAssertEqual(blind.rows, [["2026-12-08", "10", "com.apple.Terminal", "12.0"]])

        let sample = try store.sample(table: "key_stats")
        XCTAssertEqual(sample.columns, ["day", "mode", "key_code", "char", "presses", "errors", "cost_s"])
        XCTAssertEqual(sample.rows.first?.prefix(5).map { $0 }, ["2026-12-08", "prose", "17", "t", "30"])
        XCTAssertThrowsError(try store.sample(table: "kv"))

        try store.deleteAllData()
        XCTAssertEqual(try store.inventory().map(\.rows), [0, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertTrue(try store.keyboardStats(in: day).isEmpty)
        XCTAssertEqual(try store.blindSeconds(in: day), 0)
        XCTAssertEqual(try store.loadSettings().gapThreshold, 4, "settings survive a data wipe")
    }

    func testDatabaseFilesAreOwnerOnly() throws {
        let store = try makeStore()
        try store.save(deltas())
        // The write-ahead log and its index hold the same aggregates as the main file.
        for suffix in ["", "-wal", "-shm"] {
            let path = store.url.path + suffix
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "\(suffix) missing")
            let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            XCTAssertEqual(permissions, 0o600, "keystat.sqlite\(suffix)")
        }
    }

    /// The schema has no column that could hold typed text: the only text columns are the day,
    /// the mode, a single key's character, a two-letter pair and the bundle identifier of an app
    /// that held secure input, for editor activity a short editor name and language identifier, and
    /// for keyboards the keyboard's label and the layout's identifier and name as macOS reports them.
    /// Rows from another Mac add that Mac's random id and the label its owner gave it.
    func testSchemaHoldsNoFreeText() throws {
        let store = try makeStore()
        var d = PendingDeltas()
        d.keys[KeyStatKey(day: "2026-12-08", modeID: "prose", keyCode: 0, char: "a")] = KeyStat(presses: 1)
        d.bigrams[BigramKey(day: "2026-12-08", bigram: "th")] = BigramStat(count: 1)
        d.hourly[HourKey(day: "2026-12-08", hour: 10, modeID: "prose")] = Totals()
        d.bursts.append(BurstRecord(start: Date(), day: "2026-12-08", duration: 1, modeID: "prose",
                                    chars: 1, deleted: 0, words: 0, cleanWords: 0, cleanChars: 0))
        d.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: InputLayout(id: "com.apple.keylayout.US", name: "U.S."))] = Totals()
        try store.save(d)
        try store.addBlindTime(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal", seconds: 2)
        let editorLine: Substring = #"{"v":1,"w":"11111111-2222-3333-4444-555555555555","seq":0,"ts":1796796960000,"editor":"vscode","lang":"python","typed":1,"deleted":0,"other":0,"undo":0,"composed":0,"errUp":0,"errDown":0,"warnUp":0,"warnDown":0}"#
        let editorRecord = try XCTUnwrap(EditorRecord.parse(editorLine, now: Date(timeIntervalSince1970: 1_796_800_000)))
        try store.ingest([editorRecord], writer: editorRecord.writer, file: 0, offset: 0)
        try store.addPractice(day: "2026-12-08", pair: "th", PracticeStat(drills: 1, chars: 40, errors: 2, seconds: 12))
        try store.replaceSynced(machine: "11111111-2222-3333-4444-555555555555", label: "Mac",
                                rows: [(HourKey(day: "2026-12-08", hour: 10, modeID: "prose"), Totals())])
        XCTAssertEqual(try store.inventory().map(\.table).sorted(), ["bigram_stats", "blind", "bursts", "editor_stats", "hourly", "key_stats", "keyboard_stats", "practice", "synced_hourly"])
        for table in try store.inventory().map(\.table) {
            let sample = try store.sample(table: table)
            XCTAssertFalse(sample.rows.isEmpty, table)
            for row in sample.rows {
                for (column, value) in zip(sample.columns, row) where !["day", "mode", "holder", "editor", "lang", "keyboard", "layout", "layout_name", "machine", "label"].contains(column) {
                    XCTAssertTrue(Double(value) != nil || value.count <= 2, "\(table).\(column) holds '\(value)'")
                }
            }
        }
    }

    func testEndToEndFromEngineToStore() throws {
        struct AnyWord: WordChecker { func isKnownWord(_ word: String) -> Bool { true } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let engine = TypingEngine(checker: AnyWord(), calendar: calendar)
        engine.setMode(.prose)
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 10))!
        for (index, character) in "the quick brown fox ".enumerated() {
            let offset = Double(index) * 0.25
            engine.handle(KeyInput(uptime: 100 + offset, wall: start + offset, keyCode: 0, characters: String(character)))
        }
        engine.endBurst()

        let store = try makeStore()
        try store.save(engine.drain())
        let totals = try store.totals(in: day)
        XCTAssertEqual(totals.chars, 20)
        XCTAssertEqual(totals.cleanWords, 4)
        XCTAssertEqual(totals.cleanChars, 16)
        XCTAssertEqual(totals.activeSeconds, 4.75, accuracy: 1e-9)
        XCTAssertEqual(totals.sessionSeconds, 4.75, accuracy: 1e-9)
        XCTAssertEqual(totals.netWPM!, 4 / (4.75 / 60), accuracy: 1e-6, "four correct words")
        XCTAssertEqual(try store.bursts(in: day).first?.cleanWords, 4)
        XCTAssertEqual(try store.bursts(in: day).first?.cleanChars, 16)
        XCTAssertEqual(Insights.medianBurstNetWPM(try store.bursts(in: day)) ?? 0, 0, "a 4.75 s burst is under the 5 s floor")
    }

    // MARK: - Blind time

    func testBlindTimeAddsUpAndSortsHoldersLongestFirst() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.blindSeconds(in: day), 0)
        XCTAssertTrue(try store.blindByHolder(in: day).isEmpty)

        try store.addBlindTime(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal", seconds: 30)
        try store.addBlindTime(day: "2026-12-08", hour: 10, holder: "com.apple.Terminal", seconds: 12.5)
        try store.addBlindTime(day: "2026-12-08", hour: 11, holder: "com.apple.Terminal", seconds: 20)
        try store.addBlindTime(day: "2026-12-08", hour: 11, holder: "unknown", seconds: 90)
        try store.addBlindTime(day: "2026-12-07", hour: 9, holder: "com.apple.loginwindow", seconds: 500)

        XCTAssertEqual(try store.blindSeconds(in: day), 152.5, accuracy: 1e-9)
        let today = try store.blindByHolder(in: day)
        XCTAssertEqual(today.map(\.holder), ["unknown", "com.apple.Terminal"])
        XCTAssertEqual(today.map(\.seconds), [90, 62.5])

        let week = DayRange(from: "2026-12-02", to: "2026-12-08")
        XCTAssertEqual(try store.blindSeconds(in: week), 652.5, accuracy: 1e-9)
        XCTAssertEqual(try store.blindByHolder(in: week).map(\.holder), ["com.apple.loginwindow", "unknown", "com.apple.Terminal"])
        // One row per day, hour and holder.
        XCTAssertEqual(try store.inventory().first { $0.table == "blind" }?.rows, 4)
    }

    // MARK: - Schema versions

    private func userVersion(_ url: URL) throws -> Int {
        try Database(path: url.path).query("PRAGMA user_version") { $0.int(0) }.first ?? -1
    }

    private func columns(_ table: String, _ url: URL) throws -> [String] {
        try Database(path: url.path).query("SELECT name FROM pragma_table_info('\(table)')") { $0.text(0) }
    }

    func testNewDatabaseIsCreatedAtTheCurrentVersion() throws {
        let store = try makeStore()
        XCTAssertEqual(try userVersion(store.url), Store.schemaVersion)
        XCTAssertTrue(try columns("hourly", store.url).contains("lines"))
        XCTAssertTrue(try columns("hourly", store.url).contains("clean_chars"))
        XCTAssertTrue(try columns("hourly", store.url).contains("session_s"))
        XCTAssertTrue(try columns("bursts", store.url).contains("clean_chars"))
        XCTAssertEqual(try columns("blind", store.url), ["day", "hour", "holder", "seconds"])
    }

    /// A database written before schema versions existed: the first schema, at user_version 0.
    func testVersionZeroDatabaseIsMigratedAndKeepsItsRows() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("old.sqlite")
        do {
            let old = try Database(path: url.path)
            try old.execute("""
            CREATE TABLE hourly(
                day TEXT NOT NULL, hour INTEGER NOT NULL, mode TEXT NOT NULL,
                active_s REAL NOT NULL DEFAULT 0, chars INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
                words INTEGER NOT NULL DEFAULT 0, clean_words INTEGER NOT NULL DEFAULT 0,
                nav_keys INTEGER NOT NULL DEFAULT 0, shortcut_keys INTEGER NOT NULL DEFAULT 0,
                nav_s REAL NOT NULL DEFAULT 0, correction_s REAL NOT NULL DEFAULT 0,
                iki_n INTEGER NOT NULL DEFAULT 0, iki_sum REAL NOT NULL DEFAULT 0, iki_sumsq REAL NOT NULL DEFAULT 0,
                PRIMARY KEY(day, hour, mode)) WITHOUT ROWID;
            CREATE TABLE key_stats(
                day TEXT NOT NULL, mode TEXT NOT NULL, key_code INTEGER NOT NULL, char TEXT NOT NULL,
                presses INTEGER NOT NULL DEFAULT 0, errors INTEGER NOT NULL DEFAULT 0, cost_s REAL NOT NULL DEFAULT 0,
                PRIMARY KEY(day, mode, key_code, char)) WITHOUT ROWID;
            CREATE TABLE bigram_stats(
                day TEXT NOT NULL, bigram TEXT NOT NULL,
                count INTEGER NOT NULL DEFAULT 0, errors INTEGER NOT NULL DEFAULT 0,
                cost_s REAL NOT NULL DEFAULT 0, interval_s REAL NOT NULL DEFAULT 0,
                PRIMARY KEY(day, bigram)) WITHOUT ROWID;
            CREATE TABLE bursts(
                id INTEGER PRIMARY KEY, start_ts REAL NOT NULL, day TEXT NOT NULL, duration_s REAL NOT NULL,
                mode TEXT NOT NULL, chars INTEGER NOT NULL, deleted INTEGER NOT NULL,
                words INTEGER NOT NULL, clean_words INTEGER NOT NULL);
            CREATE INDEX bursts_day ON bursts(day);
            CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
            INSERT INTO hourly(day, hour, mode, active_s, chars, deleted, words, clean_words, nav_keys,
                shortcut_keys, nav_s, correction_s, iki_n, iki_sum, iki_sumsq)
                VALUES('2026-12-08', 10, 'prose', 60, 300, 15, 55, 50, 4, 2, 1.5, 6, 299, 60, 14);
            INSERT INTO key_stats VALUES('2026-12-08', 'prose', 17, 't', 30, 3, 2);
            INSERT INTO bigram_stats VALUES('2026-12-08', 'th', 20, 2, 1.5, 3);
            INSERT INTO bursts(start_ts, day, duration_s, mode, chars, deleted, words, clean_words)
                VALUES(1800000000, '2026-12-08', 60, 'prose', 300, 15, 55, 50);
            INSERT INTO kv VALUES('settings', '{"gapThreshold": 5}');
            """)
        }
        XCTAssertEqual(try userVersion(url), 0)
        XCTAssertFalse(try columns("hourly", url).contains("clean_chars"))

        let store = try Store(url: url)
        XCTAssertEqual(try userVersion(url), Store.schemaVersion)

        // Old rows survive. Their new columns read 0, so their net WPM reads 0.
        var expected = Totals()
        expected.activeSeconds = 60
        expected.chars = 300
        expected.deleted = 15
        expected.words = 55
        expected.cleanWords = 50
        expected.navKeys = 4
        expected.shortcutKeys = 2
        expected.navSeconds = 1.5
        expected.correctionSeconds = 6
        expected.ikiCount = 299
        expected.ikiSum = 60
        expected.ikiSumSq = 14
        XCTAssertEqual(try store.totals(in: day), expected)
        // Rows from the first schema have no misspelt-word count, so every word in them counts.
        XCTAssertEqual(try store.totals(in: day).netWPM!, 55, accuracy: 1e-9)
        XCTAssertEqual(try store.totals(in: day).grossWPM!, 60, accuracy: 1e-9)
        XCTAssertEqual(try store.keyStats(in: day), [KeyStatRow(keyCode: 17, char: "t", stat: KeyStat(presses: 30, errors: 3, costSeconds: 2))])
        XCTAssertEqual(try store.bigrams(in: day).first?.stat.count, 20)
        let oldBurst = try XCTUnwrap(try store.bursts(in: day).first)
        XCTAssertEqual(oldBurst.cleanWords, 50)
        XCTAssertEqual(oldBurst.cleanChars, 0)
        XCTAssertEqual(try store.loadSettings().gapThreshold, 5)

        // The new columns and the new table work, and add onto the old rows.
        try store.save(deltas())
        let totals = try store.totals(in: day)
        XCTAssertEqual(totals.chars, 600)
        XCTAssertEqual(totals.cleanChars, 250)
        XCTAssertEqual(totals.sessionSeconds, 90)
        XCTAssertEqual(try store.bursts(in: day).map(\.cleanChars), [0, 250])
        try store.addBlindTime(day: "2026-12-08", hour: 10, holder: "unknown", seconds: 4)
        XCTAssertEqual(try store.blindSeconds(in: day), 4)

        // Opening again changes nothing.
        let again = try Store(url: url)
        XCTAssertEqual(try userVersion(url), Store.schemaVersion)
        XCTAssertEqual(try again.totals(in: day), totals)
        XCTAssertEqual(try columns("hourly", url).filter { $0 == "clean_chars" || $0 == "session_s" }.count, 2)
    }
}
