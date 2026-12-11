import XCTest
@testable import KeystatCore

struct SetChecker: WordChecker {
    var words: Set<String> = ["the", "quick", "brown", "fox", "a", "word", "hello", "world", "don't", "cat"]
    func isKnownWord(_ word: String) -> Bool { words.contains(word.lowercased()) }
}

/// Feeds text to an engine on a fake clock.
final class Typist {
    let engine: TypingEngine
    var uptime: TimeInterval = 1000
    var wall: Date

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Starts at 2026-12-08 10:00:00 UTC.
    init(mode: Mode? = .prose, gap: TimeInterval = 3) {
        engine = TypingEngine(checker: SetChecker(), gapThreshold: gap, calendar: Typist.utc)
        wall = Typist.utc.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 10))!
        engine.setMode(mode)
    }

    func wait(_ seconds: TimeInterval) {
        uptime += seconds
        wall += seconds
    }

    /// Types each character `interval` seconds after the previous key. "⌫" is Delete, "←" is left arrow.
    func type(_ text: String, interval: TimeInterval = 0.2) {
        for character in text {
            wait(interval)
            switch character {
            case "⌫": key(51, "\u{7F}")
            case "←": key(123, "\u{F702}")
            case "\n": key(36, "\r")
            case "\t": key(48, "\t")
            // Key code 0 for every printable key: the engine tells them apart by character.
            default: key(character == " " ? 49 : 0, String(character))
            }
        }
    }

    func key(_ code: UInt16, _ characters: String, command: Bool = false, option: Bool = false, isRepeat: Bool = false) {
        engine.handle(KeyInput(
            uptime: uptime, wall: wall, keyCode: code, characters: characters,
            command: command, option: option, isRepeat: isRepeat
        ))
    }

    var totals: Totals { engine.pending.hourly.values.reduce(.zero, +) }

    /// Ends the burst first. In coding and terminal modes counts are held back until the burst is
    /// judged code or prose, so they only show up once it has ended.
    var filedTotals: Totals {
        engine.endBurst()
        return totals
    }

    func filed(_ modeID: String) -> Totals {
        engine.endBurst()
        return engine.pending.hourly.filter { $0.key.modeID == modeID }.values.reduce(.zero, +)
    }
}

final class TypingEngineTests: XCTestCase {
    func testClassification() {
        func kind(_ code: UInt16, _ chars: String, command: Bool = false, control: Bool = false, option: Bool = false) -> KeyKind {
            KeyKind.classify(KeyInput(uptime: 0, wall: Date(), keyCode: code, characters: chars,
                                      command: command, control: control, option: option))
        }
        XCTAssertEqual(kind(0, "a"), .character("a"))
        XCTAssertEqual(kind(49, " "), .character(" "))
        XCTAssertEqual(kind(36, "\r"), .character("\n"))
        XCTAssertEqual(kind(48, "\t"), .character("\t"))
        XCTAssertEqual(kind(51, "\u{7F}"), .backspace(word: false))
        XCTAssertEqual(kind(51, "\u{7F}", option: true), .backspace(word: true))
        XCTAssertEqual(kind(51, "\u{7F}", command: true), .shortcut)
        XCTAssertEqual(kind(123, "\u{F702}"), .navigation)
        XCTAssertEqual(kind(53, "\u{1B}"), .navigation)
        XCTAssertEqual(kind(8, "c", command: true), .shortcut)
        XCTAssertEqual(kind(8, "\u{3}", control: true), .shortcut)
        XCTAssertEqual(kind(14, ""), .ignored)
        XCTAssertEqual(kind(14, "é", option: true), .character("é"))
    }

    func testActiveTimeExcludesGapsOverThreshold() {
        let t = Typist()
        t.type("the ", interval: 0.5)   // 4 keys: 3 gaps of 0.5 s
        t.wait(10)
        t.type("fox ", interval: 0.5)   // new burst: 3 gaps of 0.5 s
        XCTAssertEqual(t.totals.activeSeconds, 3.0, accuracy: 1e-9)
        XCTAssertEqual(t.totals.chars, 8)
        t.engine.endBurst()
        XCTAssertEqual(t.engine.pending.bursts.count, 2)
        XCTAssertEqual(t.engine.pending.bursts[0].duration, 1.5, accuracy: 1e-9)
    }

    func testGapExactlyAtThresholdStaysInBurst() {
        let t = Typist()
        t.type("a", interval: 0.25)     // binary-exact times, so the 3.0 s gap is exactly 3.0
        t.type("b", interval: 3.0)
        t.type("c", interval: 3.5)
        XCTAssertEqual(t.totals.activeSeconds, 3.0, accuracy: 1e-9)
    }

    func testThresholdIsAdjustable() {
        let t = Typist(gap: 10)
        t.type("ab", interval: 8)
        XCTAssertEqual(t.totals.activeSeconds, 8, accuracy: 1e-9)
    }

    func testCleanWordsNeedDictionaryAndNoBackspace() {
        let t = Typist()
        t.type("the quick xqzv fox ")
        XCTAssertEqual(t.totals.words, 4)
        XCTAssertEqual(t.totals.cleanWords, 3, "xqzv is not in the dictionary")

        let u = Typist()
        u.type("teh⌫⌫he fox ")          // corrected word is not clean, the next one is
        XCTAssertEqual(u.totals.words, 2)
        XCTAssertEqual(u.totals.cleanWords, 1)
    }

    func testPunctuationAndReturnCommitWords() {
        let t = Typist()
        t.type("hello, world.\nthe fox\n")
        XCTAssertEqual(t.totals.words, 4)
        XCTAssertEqual(t.totals.cleanWords, 4)
    }

    func testApostropheStaysInsideWordAndNumbersAreClean() {
        let t = Typist()
        t.type("don't 2026 ")
        XCTAssertEqual(t.totals.words, 2)
        XCTAssertEqual(t.totals.cleanWords, 2)
    }

    func testNetAndGrossWPM() {
        let t = Typist()
        // 20 characters, 19 gaps of 0.3 s = 5.7 s active, 4 clean words holding 16 characters.
        t.type("the quick brown fox ", interval: 0.3)
        let totals = t.totals
        XCTAssertEqual(totals.activeSeconds, 5.7, accuracy: 1e-9)
        XCTAssertEqual(totals.cleanChars, 16)
        XCTAssertEqual(totals.netWPM!, 4 / (5.7 / 60), accuracy: 1e-6, "four correct words")
        XCTAssertEqual(totals.grossWPM!, (20.0 / 5) / (5.7 / 60), accuracy: 1e-6)
    }

    func testAccuracyCountsDeletedCharacters() {
        let t = Typist()
        t.type("abcd⌫⌫ef")             // 6 typed, 2 deleted
        XCTAssertEqual(t.totals.chars, 6)
        XCTAssertEqual(t.totals.deleted, 2)
        XCTAssertEqual(t.totals.accuracy!, 1 - 2.0 / 6, accuracy: 1e-9)
    }

    func testSlipIsChargedToTheKeyAndPairThatWereMeant() {
        let t = Typist()
        t.type("tj⌫he ")                // meant "th", hit "j"
        let keys = t.engine.pending.keys
        func stat(_ char: String) -> KeyStat { keys.first { $0.key.char == char }!.value }
        XCTAssertEqual(stat("j").errors, 0, "the key hit by mistake is not blamed")
        XCTAssertEqual(stat("h").errors, 1)
        XCTAssertEqual(stat("h").presses, 1)
        let bigrams = Dictionary(uniqueKeysWithValues: t.engine.pending.bigrams.map { ($0.key.bigram, $0.value) })
        XCTAssertEqual(bigrams["tj"]?.errors, 0)
        XCTAssertEqual(bigrams["th"]?.count, 1, "the corrected use of the pair is counted once")
        XCTAssertEqual(bigrams["th"]?.errors, 1)
        XCTAssertEqual(bigrams["he"]?.errors, 0)
    }

    func testSlipNoticedLateIsChargedWhereRetypingStarts() {
        let t = Typist()
        t.type("teh⌫⌫he ")              // deleted back to "t", retyping starts with "h"
        let bigrams = Dictionary(uniqueKeysWithValues: t.engine.pending.bigrams.map { ($0.key.bigram, $0.value) })
        XCTAssertEqual(bigrams["th"]?.errors, 1)
        XCTAssertEqual(t.engine.pending.keys.values.reduce(0) { $0 + $1.errors }, 1, "one slip, one error")
    }

    func testBackspaceAfterAPauseOrNavigationBlamesNoKey() {
        let t = Typist()
        t.type("the ")
        t.wait(10)
        t.type("⌫⌫ox ")                 // editing old text, not a slip
        XCTAssertEqual(t.engine.pending.keys.values.reduce(0) { $0 + $1.errors }, 0)
        XCTAssertEqual(t.totals.deleted, 2)

        let u = Typist()
        u.type("tj⌫←he ")               // slip, then the cursor moves before any retyping
        XCTAssertEqual(u.engine.pending.keys.values.reduce(0) { $0 + $1.errors }, 0)
    }

    func testSlipAtTheStartOfAWordChargesTheKeyButNoPair() {
        let t = Typist()
        t.type("a j⌫he ")
        XCTAssertEqual(t.engine.pending.keys.first { $0.key.char == "h" }!.value.errors, 1)
        XCTAssertEqual(t.engine.pending.bigrams.values.reduce(0) { $0 + $1.errors }, 0)
    }

    func testCorrectionCostCoversBackspaceRunAndRetyping() {
        let t = Typist()
        // t,e,h then ⌫⌫ then h,e then space. Gaps of 0.2 s.
        // Correction time: ⌫→⌫, ⌫→h, h→e = 3 gaps = 0.6 s. The gap into the first ⌫ and the one into space are not.
        t.type("teh⌫⌫he ")
        XCTAssertEqual(t.totals.correctionSeconds, 0.6, accuracy: 1e-9)
        // All of it lands on the key and pair that were meant, including the time before they were known.
        let h = t.engine.pending.keys.first { $0.key.char == "h" }!.value
        XCTAssertEqual(h.costSeconds, 0.6, accuracy: 1e-9)
        XCTAssertEqual(t.engine.pending.bigrams.first { $0.key.bigram == "th" }!.value.costSeconds, 0.6, accuracy: 1e-9)
    }

    func testNavigationAndShortcutsAreNotTypingOrErrors() {
        let t = Typist()
        t.type("ab")
        t.wait(0.2); t.key(123, "\u{F702}")
        t.wait(0.2); t.key(123, "\u{F702}")
        t.wait(0.2); t.key(8, "c", command: true)
        let totals = t.totals
        XCTAssertEqual(totals.chars, 2)
        XCTAssertEqual(totals.navKeys, 2)
        XCTAssertEqual(totals.shortcutKeys, 1)
        XCTAssertEqual(totals.deleted, 0)
        XCTAssertEqual(totals.activeSeconds, 0.2, accuracy: 1e-9, "navigation does not extend typing time")
        XCTAssertEqual(totals.navSeconds, 0.4, accuracy: 1e-9)
    }

    func testNavigationDropsTheWordInProgress() {
        let t = Typist()
        t.type("hel←lo the ")
        XCTAssertEqual(t.totals.words, 2, "'lo' and 'the' are committed, 'hel' was dropped")
        XCTAssertEqual(t.totals.cleanWords, 1)
    }

    func testTokenRuleForCoding() {
        let t = Typist(mode: .coding)
        t.type("foo(bar_1); xyzzy ")
        // foo ( bar_1 ); xyzzy
        XCTAssertEqual(t.filedTotals.words, 3, "foo, bar_1, xyzzy: brackets and semicolons are not words")
        XCTAssertEqual(t.totals.cleanWords, 3, "identifiers need no dictionary")

        let u = Typist(mode: .coding)
        u.type("fo0⌫o = 1\n")
        XCTAssertEqual(u.filedTotals.words, 2, "foo and 1; the = is not a word")
        XCTAssertEqual(u.totals.cleanWords, 1)
    }

    func testModeSwitchSplitsStatsAndEndsBurst() {
        let t = Typist(mode: .prose)
        t.type("the ")
        t.engine.setMode(.coding)
        t.type("foo ")
        t.engine.endBurst()
        let byMode = Dictionary(grouping: t.engine.pending.hourly, by: { $0.key.modeID })
        XCTAssertEqual(byMode["prose"]?.first?.value.chars, 4)
        XCTAssertEqual(byMode["coding"]?.first?.value.chars, 4)
        XCTAssertEqual(t.engine.pending.bursts.count, 2)
        XCTAssertEqual(t.totals.activeSeconds, 1.2, accuracy: 1e-9, "the gap across the switch is not typing time")
    }

    func testNothingRecordedWithoutAMode() {
        let t = Typist(mode: nil)
        t.type("the quick ⌫←")
        XCTAssertTrue(t.engine.pending.isEmpty)
        XCTAssertNil(t.engine.liveBurst)
    }

    func testHeldKeysAreNotTypingButHeldDeleteCounts() {
        let t = Typist()
        t.type("ab")
        for _ in 0..<5 { t.wait(0.03); t.key(0, "a", isRepeat: true) }
        XCTAssertEqual(t.totals.chars, 2)
        for _ in 0..<3 { t.wait(0.03); t.key(51, "\u{7F}", isRepeat: true) }
        XCTAssertEqual(t.totals.deleted, 3)
    }

    func testOptionDeleteRemovesTheWholeWord() {
        let t = Typist()
        t.type("hello")
        t.wait(0.2); t.key(51, "\u{7F}", option: true)
        XCTAssertEqual(t.totals.deleted, 5)
    }

    func testHourBucketsFollowTheWallClock() {
        let t = Typist()
        t.type("the ")
        t.wait(3600)
        t.type("fox ")
        XCTAssertEqual(Set(t.engine.pending.hourly.keys.map(\.hour)), [10, 11])
        XCTAssertEqual(Set(t.engine.pending.hourly.keys.map(\.day)), ["2026-12-08"])
    }

    func testRhythmConsistency() {
        let steady = Typist()
        steady.type("abcdefgh", interval: 0.2)
        XCTAssertEqual(steady.totals.rhythmCV!, 0, accuracy: 1e-6)

        let uneven = Typist()
        for (index, character) in "abcdefgh".enumerated() {
            uneven.type(String(character), interval: index % 2 == 0 ? 0.1 : 0.9)
        }
        XCTAssertGreaterThan(uneven.totals.rhythmCV!, 0.5)
    }

    func testComposingInputSourcePausesWordCounting() {
        let t = Typist()
        t.engine.wordLogicPaused = true
        t.type("the fox ")
        XCTAssertEqual(t.totals.chars, 8)
        XCTAssertEqual(t.totals.words, 1, "no real words are counted; five characters stand in for one")
        XCTAssertEqual(t.totals.cleanWords, 0)
    }

    func testComposingInputSourceFallsBackToKeystrokes() {
        let t = Typist()
        t.engine.wordLogicPaused = true
        t.type("the fox ⌫x ", interval: 0.25)   // 10 character keys and a Delete: 10 gaps = 2.5 s
        XCTAssertEqual(t.totals.chars, 10)
        XCTAssertEqual(t.totals.cleanChars, 10, "every character keystroke counts, separators included")
        // Words cannot be told apart, so every five characters stand in for one: 10 keys, 2 words.
        XCTAssertEqual(t.totals.words, 2)
        XCTAssertEqual(t.totals.wrongWords, 0)
        XCTAssertEqual(t.totals.netWPM!, 2 / (2.5 / 60), accuracy: 1e-9)
        XCTAssertEqual(t.engine.liveBurst?.cleanChars, 10)

        // Back on a plain layout, only clean words add characters again.
        t.engine.wordLogicPaused = false
        t.type("the xqzv ", interval: 0.25)
        XCTAssertEqual(t.totals.cleanChars, 13)
        XCTAssertEqual(t.totals.cleanWords, 1)
    }

    func testCleanCharsCountOnlyCleanWordsWithoutTheirSeparator() {
        let t = Typist()
        t.type("the xqzv teh⌫⌫he fox, don't ")
        // Clean: the (3), fox (3), don't (5). Not clean: xqzv (unknown), the corrected word.
        XCTAssertEqual(t.totals.cleanWords, 3)
        XCTAssertEqual(t.totals.cleanChars, 11)
        t.engine.endBurst()
        XCTAssertEqual(t.engine.pending.bursts.first?.cleanChars, 11)

        let u = Typist(mode: .coding)
        u.type("foo(bar_1); fo0⌫o ")
        // Clean tokens: foo (3), ( (1), bar_1 (5), ); (2). The corrected token is not clean.
        XCTAssertEqual(u.filedTotals.cleanWords, 2)
        XCTAssertEqual(u.totals.cleanChars, 8)

        let v = Typist()
        v.type("hel←lo the ")           // a word dropped by navigation adds nothing
        XCTAssertEqual(v.totals.cleanChars, 3)
    }

    func testBurstNetWPMUsesCleanChars() {
        let t = Typist()
        t.type("the quick brown fox ", interval: 0.3)
        XCTAssertEqual(t.engine.liveBurst!.netWPM!, 4 / (5.7 / 60), accuracy: 1e-6)
        t.engine.endBurst()
        XCTAssertEqual(t.engine.pending.bursts[0].netWPM!, 4 / (5.7 / 60), accuracy: 1e-6)
    }

    func testTabIsAShortcutInTokenModes() {
        for mode in [Mode.coding, .terminal, Mode(id: "sql", name: "SQL", wordRule: .token)] {
            let t = Typist(mode: mode)
            t.type("foo\tbar ")
            XCTAssertEqual(t.engine.liveBurst?.chars, 7)
            let totals = t.filedTotals
            XCTAssertEqual(totals.shortcutKeys, 1, mode.id)
            XCTAssertEqual(totals.chars, 7, "Tab is not a character")
            XCTAssertEqual(totals.words, 1, "'foo' was dropped uncounted, 'bar' is committed")
            XCTAssertEqual(totals.cleanChars, 3)
            XCTAssertNil(t.engine.pending.keys.first { $0.key.char == "\t" })
            // Gaps: f→o, o→o, o→b (0.4 s, spanning the Tab), b→a, a→r, r→space. The Tab adds none of its own.
            XCTAssertEqual(totals.activeSeconds, 1.4, accuracy: 1e-9)
        }
    }

    func testTabAfterAPauseDoesNotStartABurstInTokenModes() {
        let t = Typist(mode: .coding)
        t.type("\t\t")
        XCTAssertNil(t.engine.liveBurst)
        XCTAssertEqual(t.totals.shortcutKeys, 2)
        XCTAssertEqual(t.totals.chars, 0)
        XCTAssertEqual(t.totals.activeSeconds, 0)
        XCTAssertEqual(t.totals.navSeconds, 0.2, accuracy: 1e-9, "timed like any other shortcut")
    }

    func testTabStaysACharacterInDictionaryModes() {
        let t = Typist()
        t.type("the\tfox ")
        XCTAssertEqual(t.totals.shortcutKeys, 0)
        XCTAssertEqual(t.totals.chars, 8)
        XCTAssertEqual(t.totals.words, 2)
        XCTAssertEqual(t.totals.cleanWords, 2)
        XCTAssertEqual(t.engine.pending.keys.first { $0.key.char == "\t" }?.value.presses, 1)
        XCTAssertEqual(t.totals.activeSeconds, 1.4, accuracy: 1e-9)
    }

    // Session tests use intervals that are exact in binary, so gaps at the limit compare exactly.

    func testSessionTimeAddsGapsBetweenKeysOfAnyKind() {
        let t = Typist()
        t.type("ab", interval: 0.25)                         // first key has nothing before it: 0.25 s
        t.wait(100); t.key(123, "\u{F702}")                  // navigation after a long think
        t.wait(300); t.key(8, "c", command: true)            // exactly at the limit still counts
        XCTAssertEqual(t.totals.sessionSeconds, 400.25, accuracy: 1e-9)
        XCTAssertEqual(t.totals.activeSeconds, 0.25, accuracy: 1e-9, "session time is not typing time")

        t.wait(300.5); t.key(0, "a")                         // over the limit: a new session, no time added
        XCTAssertEqual(t.totals.sessionSeconds, 400.25, accuracy: 1e-9)
        t.wait(2); t.key(0, "b")
        XCTAssertEqual(t.totals.sessionSeconds, 402.25, accuracy: 1e-9)
    }

    func testSessionTimeCountsHeldKeysAndKeysThatProduceNothing() {
        let t = Typist()
        t.type("a")
        t.wait(0.5); t.key(0, "a", isRepeat: true)
        t.wait(0.5); t.key(0, "a", isRepeat: true)
        t.wait(4); t.key(14, "")                             // a dead key
        t.wait(4); t.key(0, "b")
        XCTAssertEqual(t.totals.sessionSeconds, 9, accuracy: 1e-9)
        XCTAssertEqual(t.totals.chars, 2)
    }

    func testSessionGapIsAdjustable() {
        let t = Typist()
        t.engine.sessionGap = 60
        t.type("a")
        t.wait(61); t.key(0, "b")
        XCTAssertEqual(t.totals.sessionSeconds, 0)
        t.wait(60); t.key(0, "c")
        XCTAssertEqual(t.totals.sessionSeconds, 60, accuracy: 1e-9)
    }

    func testSessionTimeSurvivesAModeSwitchAndAnExcludedApp() {
        let t = Typist(mode: .prose)
        t.type("a")
        t.engine.setMode(.coding)
        t.wait(10); t.key(0, "b")
        let byMode = Dictionary(uniqueKeysWithValues: t.engine.pending.hourly.map { ($0.key.modeID, $0.value) })
        XCTAssertEqual(byMode["coding"]?.sessionSeconds ?? 0, 10, accuracy: 1e-9, "the gap goes to the new key's mode")
        XCTAssertEqual(byMode["prose"]?.sessionSeconds, 0)

        t.engine.setMode(nil)                                // an excluded app comes to the front
        t.wait(5); t.key(0, "c")                             // not recorded, and not remembered
        t.engine.setMode(.prose)
        t.wait(5); t.key(0, "d")
        XCTAssertEqual(t.totals.sessionSeconds, 20, accuracy: 1e-9, "the 10 s around the excluded app count")
        XCTAssertEqual(t.filed("prose").sessionSeconds, 10, accuracy: 1e-9, "under the mode of the key that ends the gap")
        XCTAssertEqual(t.totals.chars, 3, "the key typed with no mode is not counted")
        t.wait(5); t.key(0, "e")
        XCTAssertEqual(t.totals.sessionSeconds, 25, accuracy: 1e-9)
    }

    func testExcludedTimeLongerThanTheSessionGapEndsTheSession() {
        let t = Typist(mode: .prose)
        t.type("a")
        t.engine.setMode(nil)
        t.wait(300.5)
        t.engine.setMode(.prose)
        t.key(0, "b")
        XCTAssertEqual(t.totals.sessionSeconds, 0)

        t.engine.setMode(nil)
        t.wait(300)                                          // exactly at the limit still counts
        t.engine.setMode(.prose)
        t.key(0, "c")
        XCTAssertEqual(t.totals.sessionSeconds, 300, accuracy: 1e-9)
    }

    func testResetSessionDropsTheGapToTheNextKey() {
        let t = Typist(mode: .prose)
        t.type("a")
        t.engine.setMode(nil)                                // capture paused
        t.engine.resetSession()
        t.engine.setMode(.prose)
        t.wait(5); t.key(0, "b")
        XCTAssertEqual(t.totals.sessionSeconds, 0, "nothing spans a reset")
        t.wait(5); t.key(0, "c")
        XCTAssertEqual(t.totals.sessionSeconds, 5, accuracy: 1e-9)

        t.engine.resetSession()                              // also with a mode set
        t.wait(5); t.key(0, "d")
        XCTAssertEqual(t.totals.sessionSeconds, 5, accuracy: 1e-9)
    }

    func testSessionTimeGoesToTheHourOfTheLaterKey() {
        let t = Typist()
        t.wait(3540)                                         // 10:59:00
        t.key(0, "a")
        t.wait(120); t.key(0, "b")                           // 11:01:00
        let byHour = Dictionary(uniqueKeysWithValues: t.engine.pending.hourly.map { ($0.key.hour, $0.value) })
        XCTAssertEqual(byHour[10]?.sessionSeconds, 0)
        XCTAssertEqual(byHour[11]?.sessionSeconds ?? 0, 120, accuracy: 1e-9)
    }

    func testDrainEmptiesPendingAndKeepsTheBurstGoing() {
        let t = Typist()
        t.type("the ")
        let first = t.engine.drain()
        XCTAssertEqual(first.hourly.values.first?.chars, 4)
        XCTAssertTrue(t.engine.pending.isEmpty)
        t.type("fox ")
        t.engine.endBurst()
        XCTAssertEqual(t.engine.pending.bursts.first?.chars, 8, "the burst spans the flush")
    }

    // MARK: - Net speed

    func testAWordLeftMisspeltIsNotACorrectWord() {
        let t = Typist()
        t.type("the quick xqzv fox ")           // 19 keys; "xqzv" is not in the dictionary
        XCTAssertEqual(t.totals.chars, 19)
        XCTAssertEqual(t.totals.words, 4)
        XCTAssertEqual(t.totals.wrongWords, 1)
        XCTAssertEqual(t.totals.correctWords, 3)
        XCTAssertEqual(t.totals.cleanWords, 3)
    }

    func testAWordFixedWithBackspaceCountsAsRight() {
        let t = Typist()
        t.type("teh⌫⌫he fox ")                  // "teh" corrected to "the"
        // 10 character keys, 2 deleted; the word as it ended up is right, so nothing is misspelt.
        XCTAssertEqual(t.totals.chars, 10)
        XCTAssertEqual(t.totals.deleted, 2)
        XCTAssertEqual(t.totals.wrongWords, 0)
        XCTAssertEqual(t.totals.correctWords, 2, "the fixed word counts as correct")
        XCTAssertEqual(t.totals.cleanWords, 1, "but only 'fox' was right first time")
    }

    func testAWordLeftWrongAfterCorrectionIsMisspelt() {
        let t = Typist()
        t.type("xqzv⌫w fox ")                   // ends up as "xqzw"
        XCTAssertEqual(t.totals.wrongChars, 4)
    }

    func testAWordWhoseStartWasDeletedIsNotCalledMisspelt() {
        let t = Typist()
        // Backspacing over the space reaches into "the": the buffer no longer knows the whole word.
        t.type("the ⌫⌫⌫xqz ")
        XCTAssertEqual(t.totals.wrongChars, 0, "cannot be checked, so it is not counted against you")
    }

    func testNumbersAbbreviationsAndMixedTokensAreNotCheckedAgainstTheDictionary() {
        let t = Typist()
        t.type("PRD v2 h264 2026 API ")
        XCTAssertEqual(t.totals.words, 5)
        XCTAssertEqual(t.totals.wrongChars, 0)
    }

    func testCodeHasNoMisspeltWords() {
        let t = Typist(mode: .coding)
        t.type("let xqzv = foo(bar_1);\n")
        let coding = t.filed("coding")
        XCTAssertEqual(coding.wrongWords, 0)
        XCTAssertEqual(coding.words, 4, "let, xqzv, foo, bar_1: brackets and operators are not words")
    }

    func testProseInACodingAppCarriesItsMisspeltWords() {
        let t = Typist(mode: .coding)
        t.type("the quick xqzv brown fox ")
        XCTAssertEqual(t.filed("prompting").wrongChars, 4)
    }

    // MARK: - Code or prose in coding and terminal apps

    func testSentencesTypedInACodingAppAreFiledAsPrompting() {
        let t = Typist(mode: .coding)
        t.type("the quick brown fox ")
        XCTAssertEqual(t.totals.chars, 0, "typing counts are held back until the burst can be judged")
        XCTAssertEqual(t.engine.liveBurst?.cleanChars, 16, "the live figure already follows the verdict so far")

        let prompting = t.filed("prompting")
        XCTAssertEqual(prompting.chars, 20)
        XCTAssertEqual(prompting.words, 4)
        XCTAssertEqual(prompting.cleanWords, 4)
        XCTAssertEqual(prompting.cleanChars, 16)
        XCTAssertEqual(prompting.activeSeconds, 3.8, accuracy: 1e-9)
        XCTAssertTrue(t.filed("coding").isEmpty)
        XCTAssertEqual(t.engine.pending.bursts.map(\.modeID), ["prompting"])
        XCTAssertEqual(Set(t.engine.pending.keys.keys.map(\.modeID)), ["prompting"])
    }

    func testProseInACodingAppIsScoredByTheDictionary() {
        let t = Typist(mode: .coding)
        t.type("the quick xqzv fox ")           // a token rule would call all four clean
        XCTAssertEqual(t.filed("prompting").cleanWords, 3)
    }

    func testCodeStaysInCoding() {
        for line in ["let total = items.count + offset_1;\n", "if (index < limit) { queue.append(index) }\n",
                     "for item in items: print(item)\n", "const maxValue = getValue(userName)\n"] {
            let t = Typist(mode: .coding)
            t.type(line)
            XCTAssertFalse(t.filed("coding").isEmpty, line)
            XCTAssertTrue(t.filed("prompting").isEmpty, line)
        }
    }

    func testShellCommandsStayInTerminalAndSentencesDoNot() {
        let commands = Typist(mode: .terminal)
        commands.type("cd src && ls -la | grep xqzv\n")
        XCTAssertFalse(commands.filed("terminal").isEmpty)

        let prompt = Typist(mode: .terminal)
        prompt.type("the quick brown fox\n")
        XCTAssertFalse(prompt.filed("prompting").isEmpty)
        XCTAssertTrue(prompt.filed("terminal").isEmpty)
    }

    func testAShortBurstFollowsTheOneBeforeIt() {
        let t = Typist(mode: .coding)
        t.type("the quick brown fox ")
        t.wait(10)
        t.type("hello ")                        // one word: too little to judge
        XCTAssertEqual(t.filed("prompting").chars, 26)

        let u = Typist(mode: .coding)
        u.type("hello ")                        // nothing before it: the app decides
        XCTAssertEqual(u.filed("coding").chars, 6)

        let v = Typist(mode: .coding)
        v.type("the quick brown fox ")
        v.wait(TypingEngine.judgementCarriesSeconds + 30)
        v.type("hello ")                        // the earlier verdict is too old to carry
        XCTAssertEqual(v.filed("coding").chars, 6)
    }

    // MARK: - A hint that overrides the judgement

    func testAProseLookingBurstWithACodeHintIsFiledAsCoding() {
        let t = Typist(mode: .coding)
        var asked: [(Date, Date)] = []
        t.engine.kindHint = { start, end in
            asked.append((start, end))
            return .code
        }
        let began = t.wall.addingTimeInterval(0.2)
        t.type("the quick brown fox ")
        XCTAssertEqual(t.engine.liveBurst?.isCode, false, "the live readout keeps following what the typing looks like")
        XCTAssertTrue(asked.isEmpty, "the hint is asked once, when the burst ends")

        let coding = t.filed("coding")
        XCTAssertEqual(coding.chars, 20)
        XCTAssertEqual(coding.words, 4, "counted by the token rule, as code is")
        XCTAssertTrue(t.filed("prompting").isEmpty)
        XCTAssertEqual(t.engine.pending.bursts.map(\.modeID), ["coding"])
        XCTAssertEqual(Set(t.engine.pending.keys.keys.map(\.modeID)), ["coding"])

        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, began, "the burst starts at its first key")
        XCTAssertEqual(asked.first!.1.timeIntervalSince(began), 3.8, accuracy: 1e-6, "and ends at its start plus its duration")
    }

    func testACodeLookingBurstWithAProseHintIsFiledAsPrompting() {
        let t = Typist(mode: .coding)
        t.engine.kindHint = { _, _ in .prose }
        t.type("let total = items.count + offset_1;\n")
        XCTAssertEqual(t.engine.liveBurst?.isCode, true)
        let prompting = t.filed("prompting")
        XCTAssertEqual(prompting.chars, 36)
        XCTAssertTrue(t.filed("coding").isEmpty)
        XCTAssertEqual(t.engine.pending.bursts.map(\.modeID), ["prompting"])
    }

    func testWithoutAVerdictTheHintChangesNothing() {
        for answer in [nil, TypingKind.unclear] as [TypingKind?] {
            let plain = Typist(mode: .coding)
            let hinted = Typist(mode: .coding)
            var asked = 0
            hinted.engine.kindHint = { _, _ in
                asked += 1
                return answer
            }
            for t in [plain, hinted] {
                t.type("the quick brown fox ")
                t.wait(10)
                t.type("let total = items.count + offset_1;\n")
                t.wait(10)
                t.type("hello ")
                t.engine.endBurst()
            }
            XCTAssertEqual(asked, 3)
            // Exactly what the engine files on its own.
            XCTAssertEqual(hinted.engine.pending.hourly, plain.engine.pending.hourly)
            XCTAssertEqual(hinted.engine.pending.keys, plain.engine.pending.keys)
            XCTAssertEqual(hinted.engine.pending.bigrams, plain.engine.pending.bigrams)
            XCTAssertEqual(hinted.engine.pending.bursts, plain.engine.pending.bursts)
            XCTAssertFalse(hinted.filed("prompting").isEmpty)
            XCTAssertFalse(hinted.filed("coding").isEmpty)
        }
    }

    func testAShortBurstInheritsAVerdictThatCameFromTheHint() {
        let t = Typist(mode: .coding)
        t.engine.kindHint = { _, _ in .prose }
        t.type("let total = items.count + offset_1;\n")     // code by its looks, prose by the hint
        t.engine.endBurst()
        t.engine.kindHint = { _, _ in nil }                  // the extension stops vouching
        t.wait(10)
        t.type("hello ")                                     // too little to judge
        XCTAssertEqual(t.filed("prompting").chars, 42)
        XCTAssertTrue(t.filed("coding").isEmpty)
    }

    func testTheHintIsNotAskedOutsideCodingAndTerminalApps() {
        let t = Typist(mode: .prose)
        var asked = 0
        t.engine.kindHint = { _, _ in
            asked += 1
            return .code
        }
        t.type("the quick brown fox ")
        XCTAssertEqual(t.filed("prose").chars, 20)
        XCTAssertEqual(asked, 0)
    }

    func testOtherAppsAreNeverReclassified() {
        let t = Typist(mode: .prose)
        t.type("foo(bar_1); {x = 1}\n")
        XCTAssertFalse(t.engine.pending.isEmpty, "dictionary modes are filed at once, as before")
        XCTAssertTrue(t.filed("prompting").isEmpty)
    }

    func testReturnPressesAreCountedAsLines() {
        let t = Typist(mode: .coding)
        t.type("x = 1;\ny = 2;\n", interval: 0.25)
        let coding = t.filed("coding")
        XCTAssertEqual(coding.lines, 2)
        // 14 keys, 13 gaps of 0.25 s = 3.25 s.
        XCTAssertEqual(coding.linesPerMinute!, 2 / (3.25 / 60), accuracy: 1e-6)
    }

    func testTypingSignals() {
        var prose = TypingSignals()
        prose.nonSpaceChars = 40; prose.words = 9; prose.knownWords = 9; prose.identifiers = 9
        XCTAssertEqual(prose.kind, .prose)

        var symbols = prose
        symbols.codeSymbols = 4                 // 10% of characters
        XCTAssertEqual(symbols.kind, .code)

        var identifiers = prose
        identifiers.codeIdentifiers = 2         // 2 of 9 shaped like code
        XCTAssertEqual(identifiers.kind, .code)

        var unknown = prose
        unknown.knownWords = 5                  // under 70% in the dictionary
        XCTAssertEqual(unknown.kind, .code)

        var short = TypingSignals()
        short.nonSpaceChars = 5; short.words = 1; short.knownWords = 1
        XCTAssertEqual(short.kind, .unclear)
        short.nonSpaceChars = 3; short.codeSymbols = 3; short.words = 0
        XCTAssertEqual(short.kind, .code, "a run of brackets is code")
    }

    func testLiveBurst() {
        let t = Typist()
        XCTAssertNil(t.engine.liveBurst)
        t.type("the quick ", interval: 0.3)
        XCTAssertEqual(t.engine.liveBurst?.cleanWords, 2)
        XCTAssertEqual(t.engine.liveBurst?.cleanChars, 8)
        XCTAssertEqual(t.engine.liveBurst!.duration, 2.7, accuracy: 1e-9)
        t.engine.endBurst()
        XCTAssertNil(t.engine.liveBurst)
    }
}
