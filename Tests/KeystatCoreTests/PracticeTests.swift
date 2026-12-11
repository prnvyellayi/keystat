import XCTest
@testable import KeystatCore

final class PracticeTests: XCTestCase {
    private let vocabulary = DrillBuilder.vocabulary(fromWordList: """
    the
    then
    other
    there
    think
    though
    bath
    path
    month
    width
    Thomas
    a
    it
    cat
    dog
    extraordinarily
    don't
    """)

    /// Practice happens in Keystat's own window. Capture leaves that window out by default, so
    /// practice typing can never land in the real-work numbers.
    func testKeystatsOwnWindowsAreExcludedFromCapture() {
        XCTAssertTrue(ModeRules.defaultExcluded.contains(ModeRules.ownBundleID))
        XCTAssertEqual(ModeRules().resolve(bundleID: ModeRules.ownBundleID), .excluded)
        // The bundle's identifier is written with a capital K in Info.plist.
        XCTAssertEqual(ModeRules().resolve(bundleID: "app.keystat.Keystat"), .excluded)
    }

    func testVocabularyKeepsLowercaseWordsOfThreeToEightLetters() {
        XCTAssertEqual(vocabulary, ["the", "then", "other", "there", "think", "though", "bath", "path", "month", "width", "cat", "dog"])
    }

    func testDrillHasEightWordsWithThePairAndIsRepeatable() {
        let drill = DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 7)
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("th") })
        XCTAssertEqual(Set(drill.words).count, 8, "no word twice")
        XCTAssertFalse(drill.usesPatterns)
        XCTAssertEqual(drill, DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 7))
        XCTAssertNotEqual(drill.words, DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 8).words)
        XCTAssertEqual(drill.text.split(separator: " ").count, 8)
    }

    func testDrillFallsBackToPatternsWithoutAWordList() {
        let drill = DrillBuilder.drill(pair: "qz", vocabulary: [], seed: 1)
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.usesPatterns)
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("qz") })
        XCTAssertEqual(drill, DrillBuilder.drill(pair: "qz", vocabulary: [], seed: 1))
        // A missing file gives an empty vocabulary, not an error.
        XCTAssertEqual(DrillBuilder.systemVocabulary(path: "/nonexistent/words"), [])
    }

    func testDrillFillsWithPatternsWhenTheListHasTooFewWords() {
        let drill = DrillBuilder.drill(pair: "at", vocabulary: vocabulary, seed: 3)   // bath, path, cat
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.usesPatterns)
        XCTAssertEqual(Set(drill.words.prefix(3)), ["bath", "path", "cat"])
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("at") })
    }

    func testPairsToPractiseFollowTheCostliestPairsFilter() {
        let rows: [(bigram: String, stat: BigramStat)] = [
            ("th", BigramStat(count: 40, errors: 4, costSeconds: 9)),
            ("é ", BigramStat(count: 40, errors: 4, costSeconds: 8)),      // not two plain letters
            ("he", BigramStat(count: 4, errors: 2, costSeconds: 7)),       // too few uses
            ("in", BigramStat(count: 40, errors: 0, costSeconds: 0)),      // no errors
            ("er", BigramStat(count: 9, errors: 1, costSeconds: 6)), ("on", BigramStat(count: 9, errors: 1, costSeconds: 5)),
            ("an", BigramStat(count: 9, errors: 1, costSeconds: 4)), ("re", BigramStat(count: 9, errors: 1, costSeconds: 3)),
            ("nd", BigramStat(count: 9, errors: 1, costSeconds: 2)),
        ]
        XCTAssertEqual(DrillBuilder.pairs(from: rows).map(\.bigram), ["th", "er", "on", "an", "re"])
    }

    func testScorerCountsMatchesByPosition() {
        let score = DrillScorer.score(target: "the path", attempt: "thr pa", seconds: 6)
        XCTAssertEqual(score.typed, 6)
        XCTAssertEqual(score.correct, 5)
        XCTAssertEqual(score.wrongPositions, [2])
        XCTAssertEqual(score.accuracy!, 5.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(score.wpm!, 12, accuracy: 1e-9)   // 6 characters ÷ 5 in a tenth of a minute
        XCTAssertFalse(score.isComplete)
    }

    func testScorerEdges() {
        let empty = DrillScorer.score(target: "the", attempt: "", seconds: 0)
        XCTAssertNil(empty.wpm)
        XCTAssertNil(empty.accuracy)
        XCTAssertFalse(empty.isComplete)
        // Under a second in, speed is not shown.
        XCTAssertNil(DrillScorer.score(target: "the", attempt: "t", seconds: 0.4).wpm)
        // Typing past the end is ignored; the line is complete, right or wrong.
        let over = DrillScorer.score(target: "the", attempt: "thxyz", seconds: 2)
        XCTAssertEqual(over.typed, 3)
        XCTAssertEqual(over.wrongPositions, [2])
        XCTAssertTrue(over.isComplete)
        XCTAssertFalse(DrillScorer.score(target: "", attempt: "", seconds: 1).isComplete)
    }

    func testNewErrorsCountsOnlyAddedCharacters() {
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "thr", previousLength: 2), 1)
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "thr", previousLength: 3), 0)
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "th", previousLength: 3), 0, "deleting adds no error")
        XCTAssertEqual(DrillScorer.newErrors(target: "the", attempt: "xxxxx", previousLength: 0), 3, "nothing past the end counts")
    }

    func testPracticeStat() {
        let stat = PracticeStat(drills: 2, chars: 100, errors: 5, seconds: 30)
        XCTAssertEqual(stat.wpm!, 40, accuracy: 1e-9)
        XCTAssertEqual(stat.accuracy!, 0.95, accuracy: 1e-9)
        XCTAssertNil(PracticeStat().wpm)
        XCTAssertNil(PracticeStat().accuracy)
    }

    private func transfer(before: BigramStat, since: BigramStat) -> PracticeTransfer {
        PracticeTransfer(pair: "th", firstPracticeDay: "2026-12-01", practice: PracticeStat(drills: 3), before: before, since: since)
    }

    func testTransferDrawsNoConclusionUnderFiftyUses() {
        XCTAssertEqual(transfer(before: BigramStat(count: 49, errors: 10), since: BigramStat(count: 500, errors: 1)).reading, .notEnoughUses)
        XCTAssertEqual(transfer(before: BigramStat(count: 500, errors: 10), since: BigramStat(count: 49, errors: 0)).reading, .notEnoughUses)
        XCTAssertEqual(transfer(before: BigramStat(), since: BigramStat()).reading, .notEnoughUses)
    }

    func testTransferComparesRatesWithEnoughUses() {
        XCTAssertEqual(transfer(before: BigramStat(count: 50, errors: 5), since: BigramStat(count: 50, errors: 2)).reading, .lower)
        XCTAssertEqual(transfer(before: BigramStat(count: 100, errors: 2), since: BigramStat(count: 100, errors: 5)).reading, .higher)
        XCTAssertEqual(transfer(before: BigramStat(count: 100, errors: 5), since: BigramStat(count: 200, errors: 10)).reading, .same)
    }

    func testTransferWindows() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let windows = try XCTUnwrap(PracticeTransfer.windows(firstDay: "2026-12-03", today: "2026-12-10", calendar: calendar))
        XCTAssertEqual(windows.before, DayRange(from: "2026-11-26", to: "2026-12-02"))
        XCTAssertEqual(windows.since, DayRange(from: "2026-12-04", to: "2026-12-10"))
        // On the day of the first practice there is no "since" yet.
        XCTAssertNil(try XCTUnwrap(PracticeTransfer.windows(firstDay: "2026-12-10", today: "2026-12-10", calendar: calendar)).since)
        XCTAssertNil(PracticeTransfer.windows(firstDay: "garbage", today: "2026-12-10", calendar: calendar))
    }
}
