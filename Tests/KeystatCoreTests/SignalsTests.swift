import XCTest
@testable import KeystatCore

final class KeyboardTests: XCTestCase {
    private let builtIn = AttachedKeyboard(name: "Apple Internal Keyboard / Trackpad", builtIn: true)
    private let external = AttachedKeyboard(name: "Example K2", builtIn: false)

    func testOnlyTheBuiltInKeyboardAttached() {
        var labeler = KeyboardLabeler()
        XCTAssertEqual(labeler.label(eventType: 91, attached: [builtIn]), "Built-in")
        XCTAssertEqual(labeler.builtInType, 91)
    }

    func testNoKeyboardListedIsUnknown() {
        var labeler = KeyboardLabeler()
        XCTAssertNil(labeler.label(eventType: 91, attached: []))
        XCTAssertNil(labeler.builtInType)
    }

    func testDesktopMacUsesTheExternalName() {
        var labeler = KeyboardLabeler()
        XCTAssertEqual(labeler.label(eventType: 40, attached: [external]), "Example K2")
        XCTAssertNil(labeler.builtInType, "an external keyboard's type is not learned as the built-in one")
        let second = AttachedKeyboard(name: "Other", builtIn: false)
        XCTAssertEqual(labeler.label(eventType: 40, attached: [external, second]), "External")
        XCTAssertEqual(labeler.label(eventType: 40, attached: [AttachedKeyboard(name: nil, builtIn: false)]), "External")
    }

    func testBothAttachedAreToldApartByTheLearnedType() {
        var labeler = KeyboardLabeler()
        XCTAssertNil(labeler.label(eventType: 91, attached: [builtIn, external]), "nothing learned yet")
        _ = labeler.label(eventType: 91, attached: [builtIn])
        XCTAssertEqual(labeler.label(eventType: 91, attached: [builtIn, external]), "Built-in")
        XCTAssertEqual(labeler.label(eventType: 40, attached: [builtIn, external]), "Example K2")
        XCTAssertEqual(labeler.label(eventType: 40, attached: [builtIn, external, external]), "External")
        XCTAssertEqual(labeler.builtInType, 91, "keys from the external keyboard do not change what was learned")
    }

    func testARememberedTypeWorksFromTheStart() {
        var labeler = KeyboardLabeler(builtInType: 91)
        XCTAssertEqual(labeler.label(eventType: 40, attached: [builtIn, external]), "Example K2")
    }

    func testProductNamesAreCleaned() {
        XCTAssertEqual(KeyboardLabeler.cleanName("  Example\n K2\u{7}  "), "Example K2")
        XCTAssertNil(KeyboardLabeler.cleanName(" \n "))
        XCTAssertNil(KeyboardLabeler.cleanName(nil))
        XCTAssertEqual(KeyboardLabeler.cleanName(String(repeating: "x", count: 200))?.count, KeyboardLabeler.maximumNameLength)
    }

    // MARK: Engine

    private let us = InputLayout(id: "com.apple.keylayout.US", name: "U.S.")
    private let dvorak = InputLayout(id: "com.apple.keylayout.Dvorak", name: "Dvorak")

    private func type(_ typist: Typist, _ text: String, keyboard: String?) {
        for character in text {
            typist.wait(0.2)
            let code: UInt16 = character == "\n" ? 36 : (character == "⌫" ? 51 : (character == " " ? 49 : 0))
            typist.engine.handle(KeyInput(
                uptime: typist.uptime, wall: typist.wall, keyCode: code,
                characters: character == "\n" ? "\r" : (character == "⌫" ? "\u{7F}" : String(character)), keyboard: keyboard
            ))
        }
    }

    func testTypingIsFiledPerKeyboardAndLayout() {
        let typist = Typist()
        typist.engine.layout = us
        type(typist, "the quick ", keyboard: "Built-in")
        typist.wait(10)
        type(typist, "brown fox\n", keyboard: "Example K2")
        typist.wait(10)
        typist.engine.layout = dvorak
        type(typist, "cax⌫t ", keyboard: "Example K2")
        typist.engine.endBurst()

        let boards = typist.engine.pending.keyboards
        XCTAssertEqual(boards.count, 3)
        let day = "2026-12-08"
        let builtIn = boards[KeyboardStatKey(day: day, keyboard: "Built-in", layout: us)]!
        XCTAssertEqual(builtIn.chars, 10)
        XCTAssertEqual(builtIn.words, 2)
        XCTAssertEqual(builtIn.cleanWords, 2)
        XCTAssertEqual(builtIn.cleanChars, 8)
        XCTAssertEqual(builtIn.activeSeconds, 1.8, accuracy: 1e-9)
        XCTAssertEqual(builtIn.deleted, 0)

        let external = boards[KeyboardStatKey(day: day, keyboard: "Example K2", layout: us)]!
        XCTAssertEqual(external.chars, 10)
        XCTAssertEqual(external.lines, 1)
        XCTAssertEqual(external.cleanChars, 8)

        let onDvorak = boards[KeyboardStatKey(day: day, keyboard: "Example K2", layout: dvorak)]!
        XCTAssertEqual(onDvorak.chars, 5)
        XCTAssertEqual(onDvorak.deleted, 1)
        XCTAssertEqual(onDvorak.words, 1)
        XCTAssertEqual(onDvorak.cleanWords, 0, "a word with a backspace in it is not clean")

        // The per-keyboard totals add up to the hourly ones.
        let all = boards.values.reduce(Totals.zero, +)
        let hourly = typist.totals
        XCTAssertEqual(all.chars, hourly.chars)
        XCTAssertEqual(all.deleted, hourly.deleted)
        XCTAssertEqual(all.words, hourly.words)
        XCTAssertEqual(all.cleanChars, hourly.cleanChars)
        XCTAssertEqual(all.lines, hourly.lines)
        XCTAssertEqual(all.activeSeconds, hourly.activeSeconds, accuracy: 1e-9)
    }

    func testAnUnknownKeyboardAndLayoutStillCount() {
        let typist = Typist()
        typist.type("the ")
        let boards = typist.engine.pending.keyboards
        XCTAssertEqual(boards.count, 1)
        XCTAssertEqual(boards.keys.first?.keyboard, "Unknown")
        XCTAssertEqual(boards.keys.first?.layoutName, "Unknown")
        XCTAssertEqual(boards.values.first?.chars, 4)
    }

    func testHeldBackBurstsInCodingAppsAreFiledPerKeyboardWhenTheyAreFiled() {
        let typist = Typist(mode: .coding)
        typist.engine.layout = us
        type(typist, "the quick brown fox hello world ", keyboard: "Built-in")
        XCTAssertTrue(typist.engine.pending.keyboards.isEmpty, "held back until the burst is judged")
        typist.engine.endBurst()

        // Judged as sentences: the keyboard's word counts follow the dictionary, as Prompting's do.
        let prompting = typist.filed(Mode.prompting.id)
        XCTAssertEqual(prompting.words, 6)
        let board = typist.engine.pending.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Built-in", layout: us)]!
        XCTAssertEqual(board.chars, prompting.chars)
        XCTAssertEqual(board.words, prompting.words)
        XCTAssertEqual(board.cleanWords, prompting.cleanWords)
        XCTAssertEqual(board.cleanChars, prompting.cleanChars)
        XCTAssertEqual(board.activeSeconds, prompting.activeSeconds, accuracy: 1e-9)
    }

    func testCodeInACodingAppIsFiledPerKeyboardByTheTokenRule() {
        let typist = Typist(mode: .coding)
        typist.engine.layout = us
        type(typist, "let total_1 = items.count + offset;\n", keyboard: "Example K2")
        let coding = typist.filed(Mode.coding.id)
        XCTAssertGreaterThan(coding.chars, 0)
        let board = typist.engine.pending.keyboards[KeyboardStatKey(day: "2026-12-08", keyboard: "Example K2", layout: us)]!
        XCTAssertEqual(board.chars, coding.chars)
        XCTAssertEqual(board.words, coding.words)
        XCTAssertEqual(board.cleanChars, coding.cleanChars)
        XCTAssertEqual(board.lines, 1)
    }
}

final class ShortcutCoachTests: XCTestCase {
    func testARunStartsAtSixPressesAndGrows() {
        var counter = KeyRunCounter()
        var runs = 0, keys = 0
        for index in 0..<9 {
            let added = counter.press(at: 10 + Double(index) * 0.2)
            runs += added.runs
            keys += added.keys
            if index == 4 { XCTAssertEqual(runs, 0, "five presses are not a run") }
        }
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(keys, 9)
    }

    func testAGapOfASecondOrAResetEndsTheRun() {
        var counter = KeyRunCounter()
        var runs = 0
        var time = 0.0
        for _ in 0..<5 { time += 0.2; runs += counter.press(at: time).runs }
        time += 1.0   // exactly a second is not "under 1 second"
        for _ in 0..<5 { time += 0.2; runs += counter.press(at: time).runs }
        XCTAssertEqual(runs, 0)
        counter.reset()
        for _ in 0..<5 { time += 0.2; runs += counter.press(at: time).runs }
        XCTAssertEqual(runs, 0)
        time += 0.99
        XCTAssertEqual(counter.press(at: time).runs, 1, "a gap just under a second keeps the run going")
    }

    private func arrows(_ typist: Typist, _ count: Int, interval: TimeInterval = 0.2, option: Bool = false, isRepeat: Bool = false) {
        for _ in 0..<count {
            typist.wait(interval)
            typist.key(124, "\u{F703}", option: option, isRepeat: isRepeat)
        }
    }

    func testArrowRunsAreCountedInTokenModes() {
        let typist = Typist(mode: .coding)
        arrows(typist, 5)
        typist.type("a")
        arrows(typist, 8)
        typist.wait(2)
        arrows(typist, 6)
        let coding = typist.filed(Mode.coding.id)
        XCTAssertEqual(coding.arrowRuns, 2)
        XCTAssertEqual(coding.arrowRunKeys, 14)
        XCTAssertEqual(coding.navKeys, 19, "navigation keys are still counted as before")
        XCTAssertEqual(coding.deleteRuns, 0)
    }

    func testMixedArrowsMakeOneRunAndOptionArrowsMakeNone() {
        let typist = Typist(mode: .terminal)
        for code in [123, 124, 125, 126, 123, 124] as [UInt16] {
            typist.wait(0.2)
            typist.key(code, "\u{F700}")
        }
        XCTAssertEqual(typist.filed(Mode.terminal.id).arrowRuns, 1)

        let jumper = Typist(mode: .coding)
        arrows(jumper, 10, option: true)
        XCTAssertEqual(jumper.filed(Mode.coding.id).arrowRuns, 0, "⌥ with an arrow is the shortcut itself")

        let holder = Typist(mode: .coding)
        arrows(holder, 1)
        arrows(holder, 20, interval: 0.05, isRepeat: true)
        let held = holder.filed(Mode.coding.id)
        XCTAssertEqual(held.arrowRuns, 1)
        XCTAssertEqual(held.arrowRunKeys, 21)
    }

    func testDeleteRunsCountSingleDeletesOnly() {
        let typist = Typist(mode: .coding)
        typist.type("let total_count = 1")
        typist.type("⌫⌫⌫⌫⌫⌫⌫")
        typist.type("x")
        typist.type("⌫⌫⌫⌫⌫")
        for _ in 0..<8 {
            typist.wait(0.2)
            typist.key(51, "\u{7F}", option: true)
        }
        let coding = typist.filed(Mode.coding.id)
        XCTAssertEqual(coding.deleteRuns, 1)
        XCTAssertEqual(coding.deleteRunKeys, 7)
        XCTAssertEqual(coding.arrowRuns, 0)
    }

    func testDeleteRunsStayWithTheAppEvenWhenTheBurstIsSentences() {
        let typist = Typist(mode: .coding)
        typist.type("the quick brown fox hello world cat")
        typist.type("⌫⌫⌫⌫⌫⌫")
        typist.type("cat ")
        XCTAssertGreaterThan(typist.filed(Mode.prompting.id).chars, 0, "the burst itself is filed as sentences")
        XCTAssertEqual(typist.filed(Mode.prompting.id).deleteRuns, 0)
        XCTAssertEqual(typist.filed(Mode.coding.id).deleteRuns, 1)
        XCTAssertEqual(typist.filed(Mode.coding.id).deleteRunKeys, 6)
    }

    func testNoRunsOutsideTokenModes() {
        let typist = Typist(mode: .prose)
        arrows(typist, 12)
        typist.type("word")
        typist.type("⌫⌫⌫⌫⌫⌫⌫⌫")
        XCTAssertEqual(typist.totals.arrowRuns, 0)
        XCTAssertEqual(typist.totals.deleteRuns, 0)
    }

    func testAModeSwitchEndsARun() {
        let typist = Typist(mode: .coding)
        arrows(typist, 4)
        typist.engine.setMode(.terminal)
        arrows(typist, 4)
        XCTAssertEqual(typist.totals.arrowRuns, 0)
    }

    func testCoachLines() {
        XCTAssertEqual(ShortcutCoach.lines(.zero), [])
        var totals = Totals()
        totals.arrowRuns = 14
        totals.arrowRunKeys = 212
        totals.deleteRuns = 9
        totals.deleteRunKeys = 87
        XCTAssertEqual(ShortcutCoach.lines(totals), [
            "14 long arrow runs (212 presses): ⌥← and ⌥→ jump a word, ⌘← and ⌘→ a line.",
            "9 long delete runs (87 presses): ⌥⌫ deletes a word, ⌘⌫ the line.",
        ])
        totals.arrowRuns = 0
        totals.deleteRuns = 1
        totals.deleteRunKeys = 6
        XCTAssertEqual(ShortcutCoach.lines(totals), ["1 long delete run (6 presses): ⌥⌫ deletes a word, ⌘⌫ the line."])
    }
}

final class CallTests: XCTestCase {
    func testTypingDuringACallIsMarkedAndStillCountsUnderItsMode() {
        let typist = Typist(mode: .chat)
        typist.type("the quick ")
        typist.engine.duringCall = true
        typist.type("brown fox ")
        typist.engine.duringCall = false
        typist.type("cat ")
        let chat = typist.filed(Mode.chat.id)
        XCTAssertEqual(chat.chars, 24)
        XCTAssertEqual(chat.callChars, 10)
        XCTAssertEqual(chat.callSeconds, 2.0, accuracy: 1e-9)
        XCTAssertEqual(chat.activeSeconds, 4.6, accuracy: 1e-9)
        XCTAssertEqual(chat.words, 5)
        XCTAssertEqual(chat.cleanWords, 5)
    }

    func testCallMarksFollowAHeldBackBurstToWhereItIsFiled() {
        let typist = Typist(mode: .coding)
        typist.engine.duringCall = true
        typist.type("the quick brown fox hello world ")
        let prompting = typist.filed(Mode.prompting.id)
        XCTAssertEqual(prompting.callChars, prompting.chars)
        XCTAssertEqual(prompting.callSeconds, prompting.activeSeconds, accuracy: 1e-9)
        XCTAssertEqual(typist.filed(Mode.coding.id).callChars, 0)
    }

    func testNothingIsMarkedWithoutACall() {
        let typist = Typist()
        typist.type("the quick ")
        XCTAssertEqual(typist.totals.callChars, 0)
        XCTAssertEqual(typist.totals.callSeconds, 0)
    }

    func testCallNote() {
        var totals = Totals()
        XCTAssertNil(CallNote.line(totals))
        totals.callSeconds = 0.4
        XCTAssertNil(CallNote.line(totals), "under a second would print as 0s")
        totals.callSeconds = 12 * 60
        XCTAssertEqual(CallNote.line(totals), "12m of typing was during calls")
    }
}

final class FatigueDetectorTests: XCTestCase {
    /// Types for `seconds` at one key per `interval`, every `backspaceEvery`-th key a backspace.
    /// Returns how many times fatigue was reported.
    @discardableResult
    private func type(
        _ detector: inout FatigueDetector, from start: inout TimeInterval, seconds: TimeInterval,
        interval: TimeInterval, backspaceEvery: Int
    ) -> Int {
        var reports = 0
        let end = start + seconds
        var index = 0
        while start < end - 1e-9 {
            index += 1
            if detector.key(at: start, index % backspaceEvery == 0 ? .backspace : .character) { reports += 1 }
            start += interval
        }
        // Land exactly on the end, so sums of intervals do not drift across a window's edge.
        start = end
        return reports
    }

    // Fresh: 240 keys a minute, 1% backspaces. Tired: 187.5 keys a minute (22% fewer), 5% backspaces.
    // Speed is characters per active minute, so backspaces slow it a little further.
    private func fresh(_ d: inout FatigueDetector, _ t: inout TimeInterval, minutes: Double = 10) -> Int {
        type(&d, from: &t, seconds: minutes * 60, interval: 0.25, backspaceEvery: 100)
    }

    private func tired(_ d: inout FatigueDetector, _ t: inout TimeInterval, minutes: Double = 10) -> Int {
        type(&d, from: &t, seconds: minutes * 60, interval: 0.32, backspaceEvery: 20)
    }

    func testReportsOnceWhenTheLastTwoWindowsAreSlowerAndMoreCorrected() {
        var detector = FatigueDetector()
        var time = 5000.0
        XCTAssertEqual(fresh(&detector, &time, minutes: 20), 0)
        XCTAssertEqual(tired(&detector, &time, minutes: 20), 0, "the fourth window is judged when the next key arrives")
        XCTAssertEqual(detector.windowsKept, 3)
        XCTAssertTrue(detector.key(at: time, .character))
        XCTAssertEqual(detector.windowsKept, 4)
        XCTAssertEqual(tired(&detector, &time, minutes: 30), 0, "once per session")
    }

    func testFourSteadyWindowsReportNothing() {
        var detector = FatigueDetector()
        var time = 0.0
        XCTAssertEqual(fresh(&detector, &time, minutes: 60), 0)
        XCTAssertEqual(detector.windowsKept, 5)
    }

    func testSlowerAloneOrMoreCorrectedAloneIsNotFatigue() {
        var slower = FatigueDetector()
        var time = 0.0
        _ = fresh(&slower, &time, minutes: 20)
        XCTAssertEqual(type(&slower, from: &time, seconds: 1500, interval: 0.32, backspaceEvery: 100), 0)

        var sloppier = FatigueDetector()
        time = 0
        _ = fresh(&sloppier, &time, minutes: 20)
        XCTAssertEqual(type(&sloppier, from: &time, seconds: 1500, interval: 0.25, backspaceEvery: 20), 0)
    }

    func testJustUnderEitherThresholdIsNotEnough() {
        // Keys 8% slower with 5% backspaces: characters come 11.7% slower, where 15% is needed.
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 20)
        XCTAssertEqual(type(&detector, from: &time, seconds: 1500, interval: 0.25 / 0.92, backspaceEvery: 20), 0)

        // 22% slower with 2% backspaces: one point up, where 1.5 are needed.
        detector = FatigueDetector()
        time = 0
        _ = fresh(&detector, &time, minutes: 20)
        XCTAssertEqual(type(&detector, from: &time, seconds: 1500, interval: 0.32, backspaceEvery: 50), 0)

        // 22% slower with 3% backspaces: two points up.
        detector = FatigueDetector()
        time = 0
        _ = fresh(&detector, &time, minutes: 20)
        XCTAssertEqual(type(&detector, from: &time, seconds: 1500, interval: 0.32, backspaceEvery: 33), 1)
    }

    func testThreeWindowsAreNotEnough() {
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 10)
        XCTAssertEqual(tired(&detector, &time, minutes: 20), 0)
        XCTAssertFalse(detector.key(at: time, .character))
        XCTAssertEqual(detector.windowsKept, 3)
    }

    func testAWindowWithUnderTwoHundredCharactersIsLeftOut() {
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 20)
        // Ten minutes of a key every four seconds: 150 keys, and none of it active time.
        XCTAssertEqual(type(&detector, from: &time, seconds: 600, interval: 4, backspaceEvery: 2), 0)
        XCTAssertEqual(tired(&detector, &time, minutes: 10), 0)
        XCTAssertEqual(detector.windowsKept, 2, "the thin window does not count")
        XCTAssertEqual(tired(&detector, &time, minutes: 10), 0)
        XCTAssertTrue(detector.key(at: time, .character), "four kept windows, the thin one skipped")
    }

    func testAFiveMinuteGapStartsANewSession() {
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 20)
        time += 301
        XCTAssertEqual(tired(&detector, &time, minutes: 30), 0, "the fresh windows belong to the session before")
        XCTAssertEqual(detector.windowsKept, 2)
    }

    func testOtherKeysKeepTheSessionAliveButCountForNothing() {
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 20)
        // Seven minutes of arrow keys, then back to typing in the same session.
        for _ in 0..<42 {
            XCTAssertFalse(detector.key(at: time, .other))
            time += 10
        }
        // The session is still the one the fresh windows belong to: the three minutes left of the
        // third window and the whole fourth are tired typing, so the report comes at minute 40.
        XCTAssertEqual(tired(&detector, &time, minutes: 13), 0)
        XCTAssertEqual(detector.windowsKept, 3)
        XCTAssertEqual(tired(&detector, &time, minutes: 5), 1)
        XCTAssertEqual(detector.windowsKept, 4)
    }

    func testANewSessionCanReportAgainAndSleepEndsTheSession() {
        var detector = FatigueDetector()
        var time = 0.0
        _ = fresh(&detector, &time, minutes: 20)
        XCTAssertEqual(tired(&detector, &time, minutes: 25), 1)
        detector.endSession()
        XCTAssertEqual(detector.windowsKept, 0)
        _ = fresh(&detector, &time, minutes: 20)
        XCTAssertEqual(tired(&detector, &time, minutes: 25), 1)
    }

    func testTheMessageIsFixedText() {
        XCTAssertEqual(FatigueDetector.message, "Your typing has slowed and corrections are up over this session. A short break may help.")
    }
}

final class SignalSettingsTests: XCTestCase {
    func testFatigueNudgesDefaultOffAndSurviveARoundTrip() throws {
        XCTAssertFalse(UserSettings().fatigueNudges)
        let old = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"gapThreshold":3}"#.utf8))
        XCTAssertFalse(old.fatigueNudges, "settings saved before the nudge existed")
        var settings = UserSettings()
        settings.fatigueNudges = true
        let decoded = try JSONDecoder().decode(UserSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.fatigueNudges)
    }
}

final class WeeklyReportNoticeTests: XCTestCase {
    private var utc: Calendar { Typist.utc }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    // 2026-12-07 is a Monday.
    func testNothingIsDueBeforeMondayNine() {
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(7, 8, 59), lastNotifiedWeek: nil, calendar: utc))
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(7, 8, 59), lastNotifiedWeek: "2026-11-30", calendar: utc))
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(7, 0), lastNotifiedWeek: "2026-11-23", calendar: utc),
                     "the week before was missed; its notification is not made up for on Monday morning")
    }

    func testDueFromMondayNineUntilTheWeekEnds() {
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(7, 9), lastNotifiedWeek: nil, calendar: utc), "2026-12-07")
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(7, 9), lastNotifiedWeek: "2026-11-30", calendar: utc), "2026-12-07")
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(9, 15), lastNotifiedWeek: "2026-11-30", calendar: utc), "2026-12-07",
                       "the agent was not running on Monday")
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(13, 23, 59), lastNotifiedWeek: nil, calendar: utc), "2026-12-07", "Sunday night")
    }

    func testOncePerWeek() {
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(7, 9, 1), lastNotifiedWeek: "2026-12-07", calendar: utc))
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(13, 23, 59), lastNotifiedWeek: "2026-12-07", calendar: utc))
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(14, 8), lastNotifiedWeek: "2026-12-07", calendar: utc))
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(14, 9), lastNotifiedWeek: "2026-12-07", calendar: utc), "2026-12-14")
    }

    func testAClockSetBackDoesNotNotifyAgain() {
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(9, 12), lastNotifiedWeek: "2026-12-14", calendar: utc))
    }

    func testTheWeekIsTheOneAfterTheReportedWeek() {
        let now = date(9, 12)
        let reported = WeeklyReport.lastCompleteWeek(now: now, calendar: utc).week
        XCTAssertEqual(reported.to, "2026-12-06")
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: now, lastNotifiedWeek: nil, calendar: utc), "2026-12-07")
    }

    func testTheWeekFollowsTheLocalCalendar() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // Monday 00:30 UTC is Monday 09:30 in Tokyo; Sunday 23:30 UTC is Monday 08:30 there.
        XCTAssertEqual(WeeklyReportNotice.weekDue(now: date(7, 0, 30), lastNotifiedWeek: nil, calendar: tokyo), "2026-12-07")
        XCTAssertNil(WeeklyReportNotice.weekDue(now: date(6, 23, 30), lastNotifiedWeek: nil, calendar: tokyo))
    }

    private func sentences(active: Double, cleanChars: Int, chars: Int, deleted: Int) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = cleanChars / 5
        t.cleanWords = cleanChars / 5
        t.cleanChars = cleanChars
        return t
    }

    private func report(week: [WeeklyReport.Day], previous: [WeeklyReport.Day], pairs: [(bigram: String, stat: BigramStat)] = []) -> WeeklyReport {
        WeeklyReport(
            week: DayRange(from: "2026-11-30", to: "2026-12-06"), previousWeek: DayRange(from: "2026-11-23", to: "2026-11-29"),
            days: week, previousDays: previous, bursts: [], previousBursts: [], peak: nil, pairs: pairs
        )
    }

    func testBodyHoldsActiveTimeSentenceSpeedWithItsChangeAndTheTip() {
        // 3h 12m at 58 wpm against 55 the week before, and a pair that cost 45 seconds.
        let week = [WeeklyReport.Day(day: "2026-12-01", sentences: sentences(active: 11520, cleanChars: 55680, chars: 60000, deleted: 600))]
        let previous = [WeeklyReport.Day(day: "2026-11-24", sentences: sentences(active: 6000, cleanChars: 27500, chars: 30000, deleted: 300))]
        let pair = (bigram: "th", stat: BigramStat(count: 40, errors: 6, costSeconds: 45, intervalSeconds: 8))
        let body = WeeklyReportNotice.body(report(week: week, previous: previous, pairs: [pair]))
        XCTAssertEqual(body, "Active typing 3h 12m. Sentences 58 wpm net (+3 wpm on the week before). "
            + "Slips on \"th\" cost you 45s last week. Type that pair slowly a few times a day until it stops catching you.")
    }

    func testBodyWithoutAPreviousWeekOrATip() {
        let week = [WeeklyReport.Day(day: "2026-12-01", sentences: sentences(active: 600, cleanChars: 2500, chars: 3000, deleted: 30))]
        XCTAssertEqual(WeeklyReportNotice.body(report(week: week, previous: [])), "Active typing 10m. Sentences 50 wpm net.")
    }

    func testBodyForAWeekOfCodeLeavesSentencesOut() {
        var code = Totals()
        code.activeSeconds = 1200
        code.chars = 4000
        code.lines = 100
        let week = [WeeklyReport.Day(day: "2026-12-01", code: code)]
        XCTAssertEqual(WeeklyReportNotice.body(report(week: week, previous: [])), "Active typing 20m.")
    }

    func testNoBodyForAWeekWithNoTyping() {
        XCTAssertNil(WeeklyReportNotice.body(report(week: [], previous: [])))
    }

    func testTheSettingDefaultsOffAndSurvivesARoundTrip() throws {
        XCTAssertFalse(UserSettings().weeklyReportNotification)
        XCTAssertFalse(try JSONDecoder().decode(UserSettings.self, from: Data(#"{"gapThreshold":3}"#.utf8)).weeklyReportNotification)
        var settings = UserSettings()
        settings.weeklyReportNotification = true
        XCTAssertTrue(try JSONDecoder().decode(UserSettings.self, from: try JSONEncoder().encode(settings)).weeklyReportNotification)
    }
}
