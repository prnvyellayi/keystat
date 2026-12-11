import XCTest
@testable import KeystatCore

final class ModeRulesTests: XCTestCase {
    func testDefaults() {
        let rules = ModeRules()
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.dt.Xcode"), .mode(.coding))
        XCTAssertEqual(rules.resolve(bundleID: "com.jetbrains.intellij"), .mode(.coding))
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Terminal"), .mode(.terminal))
        XCTAssertEqual(rules.resolve(bundleID: "com.tinyspeck.slackmacgap"), .mode(.chat))
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Safari"), .mode(.browser))
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Notes"), .mode(.prose))
        XCTAssertEqual(rules.resolve(bundleID: "com.example.unknown"), .mode(.other))
        XCTAssertEqual(rules.resolve(bundleID: nil), .mode(.other))
        XCTAssertEqual(rules.resolve(bundleID: "com.1password.1password"), .excluded)
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Passwords"), .excluded)
    }

    func testOverridesAndExclusions() {
        var rules = ModeRules()
        rules.assign(bundleID: "com.apple.Safari", to: .prose)
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.safari"), .mode(.prose))

        rules.exclude(bundleID: "com.apple.Safari")
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Safari"), .excluded)
        XCTAssertNil(rules.overrides["com.apple.safari"])

        rules.reset(bundleID: "com.apple.Safari")
        XCTAssertEqual(rules.resolve(bundleID: "com.apple.Safari"), .mode(.browser))

        // A person can choose to measure an app that is excluded by default.
        rules.assign(bundleID: "com.bitwarden.desktop", to: .other)
        XCTAssertEqual(rules.resolve(bundleID: "com.bitwarden.desktop"), .mode(.other))
    }

    func testCustomModes() {
        var rules = ModeRules()
        let mode = rules.addCustomMode(name: "Deep Work", wordRule: .dictionary)
        XCTAssertEqual(mode?.id, "deep-work")
        XCTAssertNil(rules.addCustomMode(name: "deep work", wordRule: .token), "duplicate ID")
        XCTAssertNil(rules.addCustomMode(name: "Prose", wordRule: .token), "clashes with a built-in")
        rules.assign(bundleID: "com.example.app", to: mode!)
        XCTAssertEqual(rules.resolve(bundleID: "com.example.app"), .mode(mode!))
    }
}

final class SettingsTests: XCTestCase {
    func testPause() {
        var settings = UserSettings()
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(settings.isPaused(at: now))
        settings.pause(for: 3600, now: now)
        XCTAssertTrue(settings.isPaused(at: now.addingTimeInterval(3599)))
        XCTAssertFalse(settings.isPaused(at: now.addingTimeInterval(3601)))
        settings.pause(for: nil, now: now)
        XCTAssertTrue(settings.isPaused(at: now.addingTimeInterval(1e9)))
        settings.resume()
        XCTAssertFalse(settings.isPaused(at: now))
    }

    func testDecodingClampsThresholdAndToleratesMissingKeys() throws {
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"gapThreshold": 99}"#.utf8))
        XCTAssertEqual(decoded.gapThreshold, 10)
        XCTAssertEqual(decoded.rules, ModeRules())
        let roundTrip = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTrip, decoded)
    }
}

final class InsightsTests: XCTestCase {
    private func burst(_ duration: Double, cleanWords: Int) -> BurstRecord {
        BurstRecord(start: Date(), day: "2026-12-08", duration: duration, modeID: "prose",
                    chars: cleanWords * 5, deleted: 0, words: cleanWords, cleanWords: cleanWords, cleanChars: cleanWords * 5)
    }

    func testMedianIgnoresShortBurstsAndOneLuckyRun() {
        let bursts = [
            burst(60, cleanWords: 40), burst(60, cleanWords: 50), burst(60, cleanWords: 45),
            burst(60, cleanWords: 200),      // the lucky run
            burst(2, cleanWords: 10),        // too short to count
        ]
        XCTAssertEqual(Insights.medianBurstNetWPM(bursts)!, 47.5, accuracy: 1e-9)
        XCTAssertNil(Insights.medianBurstNetWPM([burst(2, cleanWords: 3)]))
    }

    func testMedianBurstSecondsCountsEveryBurst() {
        XCTAssertNil(Insights.medianBurstSeconds([]))
        XCTAssertEqual(Insights.medianBurstSeconds([burst(2, cleanWords: 1)]), 2)
        XCTAssertEqual(Insights.medianBurstSeconds([burst(9, cleanWords: 1), burst(2, cleanWords: 1), burst(4, cleanWords: 1)]), 4)
        XCTAssertEqual(Insights.medianBurstSeconds([burst(9, cleanWords: 1), burst(2, cleanWords: 1), burst(4, cleanWords: 1), burst(60, cleanWords: 1)]), 6.5)
    }

    func testRetypeRateIsDeletedOverTyped() {
        var totals = Totals()
        XCTAssertNil(totals.retypeRate)
        totals.chars = 200
        totals.deleted = 30
        XCTAssertEqual(totals.retypeRate!, 0.15, accuracy: 1e-12)
    }

    func testModeIDsByRuleIncludeCustomModes() {
        var rules = ModeRules()
        rules.addCustomMode(name: "Queries", wordRule: .token)
        rules.addCustomMode(name: "Journal", wordRule: .dictionary)
        XCTAssertEqual(rules.modeIDs(rule: .token), ["coding", "terminal", "queries"])
        XCTAssertEqual(rules.modeIDs(rule: .dictionary), ["prose", "prompting", "chat", "browser", "other", "journal"])
    }

    func testPeakWindowNeedsAWeekOfData() {
        var byHour: [Int: Totals] = [:]
        for hour in 9..<18 {
            var totals = Totals()
            totals.activeSeconds = 1800
            totals.words = (hour == 10 || hour == 11) ? 1800 : 1200   // 60 wpm vs 40 wpm
            byHour[hour] = totals
        }
        XCTAssertNil(Insights.peakWindow(byHour: byHour, daysWithData: 6))
        let peak = Insights.peakWindow(byHour: byHour, daysWithData: 7)
        XCTAssertEqual(peak?.startHour, 10)
        XCTAssertEqual(peak?.endHour, 12)
        XCTAssertEqual(peak!.netWPM, 60, accuracy: 1e-9)
        // Overall is (2×9000 + 7×6000) characters ÷ 5 over 9×30 minutes.
        XCTAssertEqual(peak!.uplift, 60 / (12000.0 / 270) - 1, accuracy: 1e-9)
    }

    func testNetWPMIsCorrectWordsPerMinute() {
        var t = Totals()
        t.activeSeconds = 60
        t.chars = 300
        t.words = 55
        XCTAssertEqual(t.netWPM!, 55, accuracy: 1e-9, "every word right: 55 words in a minute")

        t.wrongWords = 5                // left misspelt
        t.deleted = 30                  // corrections along the way do not take words off
        XCTAssertEqual(t.correctWords, 50)
        XCTAssertEqual(t.netWPM!, 50, accuracy: 1e-9)
        XCTAssertEqual(t.grossWPM!, 60, accuracy: 1e-9, "gross is every key ÷ 5")

        t.wrongWords = 900              // never below zero
        XCTAssertEqual(t.netWPM!, 0, accuracy: 1e-9)
    }

    func testFormat() {
        XCTAssertEqual(Format.duration(6120), "1h 42m")
        XCTAssertEqual(Format.duration(725), "12m")
        XCTAssertEqual(Format.duration(45), "45s")
        XCTAssertEqual(Format.parseDuration("1h"), 3600)
        XCTAssertEqual(Format.parseDuration("2h30m"), 9000)
        XCTAssertEqual(Format.parseDuration("90s"), 90)
        XCTAssertEqual(Format.parseDuration("15"), 900)
        XCTAssertNil(Format.parseDuration("soon"))
        XCTAssertNil(Format.parseDuration("0"))
    }
}

final class ModeRowTests: XCTestCase {
    func testAModeWithOnlySessionTimeHasNoTyping() {
        var sessionOnly = Totals()
        sessionOnly.sessionSeconds = 40
        sessionOnly.navKeys = 3
        XCTAssertFalse(sessionOnly.hasTyping)

        var typed = Totals()
        typed.chars = 1
        XCTAssertTrue(typed.hasTyping)

        var deletedOnly = Totals()
        deletedOnly.deleted = 2
        XCTAssertTrue(deletedOnly.hasTyping)
    }

    func testArrowKeysAloneLeaveAModeWithoutTyping() {
        let typist = Typist(mode: .terminal)
        typist.type("←←←")
        let terminal = typist.filed(Mode.terminal.id)
        XCTAssertGreaterThan(terminal.sessionSeconds, 0)
        XCTAssertFalse(terminal.hasTyping)
    }
}
