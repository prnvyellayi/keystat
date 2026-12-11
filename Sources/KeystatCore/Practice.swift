import Foundation

/// A repeatable random source (SplitMix64): the same seed always gives the same drill.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// One line to type: eight words that all contain the letter pair being practised.
public struct Drill: Equatable, Sendable {
    public var pair: String
    public var words: [String]
    /// True when the word list had too few words with the pair and made-up patterns filled in.
    public var usesPatterns: Bool

    public var text: String { words.joined(separator: " ") }
}

/// Builds drills from a word list. The words are a public dictionary's, never the person's own.
public enum DrillBuilder {
    public static let wordsPerLine = 8
    public static let wordLength = 3...8
    public static let pairsPerSession = 5
    /// The same filter as the dashboard's "Costliest pairs" table.
    public static let minimumPairCount = 5
    public static let defaultWordListPath = "/usr/share/dict/words"

    private static let letters = Set("abcdefghijklmnopqrstuvwxyz")

    /// Only pairs of two plain letters can be found in the word list and drilled.
    public static func isDrillable(_ pair: String) -> Bool {
        pair.count == 2 && pair.allSatisfy(letters.contains)
    }

    /// The words of a list (one per line) that can be used: lowercase a to z, 3 to 8 letters.
    /// Capitalised entries are names and are left out.
    public static func vocabulary(fromWordList text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { word in
            wordLength.contains(word.count) && word.allSatisfy(letters.contains)
        }
    }

    /// The system word list, or an empty list when the file is missing or unreadable.
    public static func systemVocabulary(path: String = defaultWordListPath) -> [String] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        return vocabulary(fromWordList: String(decoding: data, as: UTF8.self))
    }

    /// The pairs to practise: the costliest of the rows given (already ordered costliest first),
    /// keeping those with enough uses, at least one error and two plain letters.
    public static func pairs(from rows: [(bigram: String, stat: BigramStat)]) -> [(bigram: String, stat: BigramStat)] {
        Array(rows.filter { $0.stat.count >= minimumPairCount && $0.stat.errors > 0 && isDrillable($0.bigram) }
            .prefix(pairsPerSession))
    }

    /// Made-up words around a pair, for when the word list is missing or has too few words with it.
    static func patterns(for pair: String) -> [String] {
        let a = pair.prefix(1), b = pair.suffix(1)
        let vowel = "aeiou".contains(a) ? "n" : "a"
        return [
            "\(pair)\(pair)", "\(pair)\(vowel)\(pair)", "\(vowel)\(pair)\(vowel)", "\(pair)\(b)\(a)\(pair)",
            "\(vowel)\(pair)\(pair)", "\(pair)\(vowel)\(vowel)\(pair)", "\(pair)\(pair)\(vowel)", "\(b)\(pair)\(a)\(pair)",
        ]
    }

    /// A drill for the pair. The same pair, vocabulary and seed always give the same line.
    public static func drill(pair: String, vocabulary: [String], seed: UInt64) -> Drill {
        var random = SeededRandom(seed: seed ^ fingerprint(pair))
        var candidates = vocabulary.filter { $0.contains(pair) }
        var words: [String] = []
        while words.count < wordsPerLine, !candidates.isEmpty {
            words.append(candidates.remove(at: Int.random(in: 0..<candidates.count, using: &random)))
        }
        let short = words.count < wordsPerLine
        if short {
            var fill = patterns(for: pair)
            fill.shuffle(using: &random)
            words += fill.prefix(wordsPerLine - words.count)
        }
        return Drill(pair: pair, words: words, usesPatterns: short)
    }

    /// A stable number for a pair, so different pairs draw differently from the same seed.
    /// (`hashValue` changes from run to run and would not do.)
    private static func fingerprint(_ pair: String) -> UInt64 {
        pair.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 }
    }
}

/// How an attempt at a drill line stands. Counts and positions only: the attempt itself is not kept.
public struct DrillScore: Equatable, Sendable {
    /// Characters typed so far, capped at the length of the target.
    public var typed: Int
    /// Of those, how many match the target at their position.
    public var correct: Int
    /// Positions in the target where the attempt differs.
    public var wrongPositions: [Int]
    public var targetLength: Int
    /// Seconds since the first key.
    public var seconds: Double

    /// Characters ÷ 5, per minute since the first key. Nil in the first second, when it would
    /// swing wildly.
    public var wpm: Double? { seconds >= 1 ? Double(typed) / 5 / (seconds / 60) : nil }

    /// Share of typed characters that match the target at their position.
    public var accuracy: Double? { typed > 0 ? Double(correct) / Double(typed) : nil }

    /// The line counts as done once as many characters as it holds are typed, right or wrong.
    public var isComplete: Bool { targetLength > 0 && typed >= targetLength }
}

public enum DrillScorer {
    /// Compares an attempt with the target, character by character. Anything typed past the end
    /// of the target is ignored.
    public static func score(target: String, attempt: String, seconds: Double) -> DrillScore {
        let targetCharacters = Array(target)
        let attemptCharacters = Array(attempt.prefix(targetCharacters.count))
        var wrong: [Int] = []
        for (index, character) in attemptCharacters.enumerated() where character != targetCharacters[index] {
            wrong.append(index)
        }
        return DrillScore(
            typed: attemptCharacters.count, correct: attemptCharacters.count - wrong.count, wrongPositions: wrong,
            targetLength: targetCharacters.count, seconds: max(0, seconds)
        )
    }

    /// How many of the characters added since the attempt was `previousLength` long are wrong.
    /// Summed over an attempt this counts every slip, including the ones corrected afterwards.
    public static func newErrors(target: String, attempt: String, previousLength: Int) -> Int {
        let targetCharacters = Array(target)
        let attemptCharacters = Array(attempt.prefix(targetCharacters.count))
        guard previousLength < attemptCharacters.count else { return 0 }
        return (max(0, previousLength)..<attemptCharacters.count).reduce(0) {
            $0 + (attemptCharacters[$1] != targetCharacters[$1] ? 1 : 0)
        }
    }
}

/// What is stored about practice, per day and pair. Counts and seconds only.
public struct PracticeStat: Equatable, Sendable {
    /// Lines typed to the end.
    public var drills = 0
    /// Characters typed in those lines, corrected slips included.
    public var chars = 0
    /// Characters that did not match the line when typed.
    public var errors = 0
    public var seconds = 0.0

    public init(drills: Int = 0, chars: Int = 0, errors: Int = 0, seconds: Double = 0) {
        self.drills = drills
        self.chars = chars
        self.errors = errors
        self.seconds = seconds
    }

    public var wpm: Double? { seconds >= 1 ? Double(chars) / 5 / (seconds / 60) : nil }
    public var accuracy: Double? { chars > 0 ? max(0, 1 - Double(errors) / Double(chars)) : nil }
}

/// Does practising a pair show up in real work? One row per practised pair: its real-work error
/// rate in the week before the first practice, and in the days after it.
///
/// No study shows that drills improve everyday typing, so this states the two figures and says
/// which way they differ; it does not claim the practice caused the difference.
public struct PracticeTransfer: Equatable, Sendable {
    public enum Reading: Equatable, Sendable {
        /// One side or both has under `minimumUses` uses: no comparison is made.
        case notEnoughUses
        case lower
        case higher
        case same
    }

    /// A pair needs this many real-work uses on each side before the two rates are compared.
    public static let minimumUses = 50
    public static let daysBefore = 7

    public var pair: String
    public var firstPracticeDay: String
    public var practice: PracticeStat
    /// Real work in the `daysBefore` days before the first practice day.
    public var before: BigramStat
    /// Real work from the day after the first practice day onwards.
    public var since: BigramStat

    public init(pair: String, firstPracticeDay: String, practice: PracticeStat, before: BigramStat, since: BigramStat) {
        self.pair = pair
        self.firstPracticeDay = firstPracticeDay
        self.practice = practice
        self.before = before
        self.since = since
    }

    public var reading: Reading {
        guard before.count >= Self.minimumUses, since.count >= Self.minimumUses,
              let was = before.errorRate, let now = since.errorRate else { return .notEnoughUses }
        // Rates that agree to a tenth of a percentage point read as the same.
        if abs(now - was) < 0.0005 { return .same }
        return now < was ? .lower : .higher
    }

    public var readingText: String {
        switch reading {
        case .notEnoughUses: return "too few uses to compare (needs \(Self.minimumUses) before and \(Self.minimumUses) since)"
        case .lower: return "lower since"
        case .higher: return "higher since"
        case .same: return "about the same"
        }
    }

    /// The two windows of real work for a pair first practised on `firstDay`: the days before,
    /// and from the day after up to `today`. `since` is nil while no full day has passed.
    public static func windows(firstDay: String, today: String, calendar: Calendar = .current) -> (before: DayRange, since: DayRange?)? {
        let clock = DayClock(calendar: calendar)
        guard let first = clock.date(fromDay: firstDay),
              let start = calendar.date(byAdding: .day, value: -daysBefore, to: first),
              let end = calendar.date(byAdding: .day, value: -1, to: first),
              let next = calendar.date(byAdding: .day, value: 1, to: first) else { return nil }
        let nextDay = clock.day(next)
        return (DayRange(from: clock.day(start), to: clock.day(end)), nextDay <= today ? DayRange(from: nextDay, to: today) : nil)
    }

    public static let caveat = "No study shows that drills improve everyday typing. These are your own real-work figures side by side; a difference is not proof the practice caused it."
}
