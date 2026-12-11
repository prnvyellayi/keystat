import Foundation

/// The counts and timings kept for one bucket (an hour of one mode) or summed over many.
/// This is everything Keystat knows about typing speed; there is no text in it.
public struct Totals: Equatable, Sendable, Codable {
    /// Sum of inter-key gaps at or under the pause threshold.
    public var activeSeconds: Double = 0
    /// Character keystrokes, including Space, Return and Tab.
    public var chars: Int = 0
    /// Characters removed with Delete.
    public var deleted: Int = 0
    /// Words or tokens committed.
    public var words: Int = 0
    public var cleanWords: Int = 0
    /// Characters in clean words, in Unicode scalars, not counting the separator that committed
    /// each word. While a composing input method is active, every character keystroke counts instead.
    public var cleanChars: Int = 0
    /// Characters in words whose final form, after any corrections, the dictionary does not know:
    /// typos left in, but also names and terms. Shown as a figure of its own; it does not lower
    /// net speed. Always 0 for code, where there is no dictionary to check.
    public var wrongChars: Int = 0
    /// Words whose final form the dictionary does not know. `words` less these are the correct words.
    public var wrongWords: Int = 0
    public var navKeys: Int = 0
    public var shortcutKeys: Int = 0
    /// Sum of gaps between consecutive navigation or shortcut keys.
    public var navSeconds: Double = 0
    /// Time inside backspace runs and the retyping that follows them.
    public var correctionSeconds: Double = 0
    /// Count, sum and sum of squares of inter-key intervals, for rhythm consistency.
    public var ikiCount: Int = 0
    public var ikiSum: Double = 0
    public var ikiSumSq: Double = 0
    /// Time at the keyboard: the sum of gaps between consecutive key events of any kind that are
    /// no longer than the session gap (5 minutes by default).
    public var sessionSeconds: Double = 0
    /// Return presses: lines of code, commands run, paragraphs or messages ended.
    public var lines: Int = 0
    /// Runs of six or more arrow-key presses less than a second apart, in modes scored as code,
    /// and the presses in those runs.
    public var arrowRuns: Int = 0
    public var arrowRunKeys: Int = 0
    /// The same for single-character deletes.
    public var deleteRuns: Int = 0
    public var deleteRunKeys: Int = 0
    /// Active seconds and character keystrokes while the microphone was in use: typing during a
    /// call. Both are also part of `activeSeconds` and `chars`.
    public var callSeconds: Double = 0
    public var callChars: Int = 0

    public init() {}

    public static let zero = Totals()

    public static func + (a: Totals, b: Totals) -> Totals {
        var r = a
        r += b
        return r
    }

    public static func += (a: inout Totals, b: Totals) {
        a.activeSeconds += b.activeSeconds
        a.chars += b.chars
        a.deleted += b.deleted
        a.words += b.words
        a.cleanWords += b.cleanWords
        a.cleanChars += b.cleanChars
        a.wrongChars += b.wrongChars
        a.wrongWords += b.wrongWords
        a.navKeys += b.navKeys
        a.shortcutKeys += b.shortcutKeys
        a.navSeconds += b.navSeconds
        a.correctionSeconds += b.correctionSeconds
        a.ikiCount += b.ikiCount
        a.ikiSum += b.ikiSum
        a.ikiSumSq += b.ikiSumSq
        a.sessionSeconds += b.sessionSeconds
        a.lines += b.lines
        a.arrowRuns += b.arrowRuns
        a.arrowRunKeys += b.arrowRunKeys
        a.deleteRuns += b.deleteRuns
        a.deleteRunKeys += b.deleteRunKeys
        a.callSeconds += b.callSeconds
        a.callChars += b.callChars
    }

    public var isEmpty: Bool { chars == 0 && deleted == 0 && navKeys == 0 && shortcutKeys == 0 }

    /// True when something was typed or deleted. A mode can hold time at the keyboard, arrow keys
    /// or shortcuts and still have no typing; such a mode has no speed to show.
    public var hasTyping: Bool { chars > 0 || deleted > 0 }

    // Speeds are undefined until there is at least a second of active typing.
    private var activeMinutes: Double? { activeSeconds >= 1 ? activeSeconds / 60 : nil }

    /// (character keystrokes ÷ 5) ÷ active minutes.
    public var grossWPM: Double? { activeMinutes.map { Double(chars) / 5 / $0 } }

    /// Correct words ÷ active minutes. The headline number.
    /// Nil for rows saved before clean characters were recorded: they have clean words but no
    /// character count, and 0 would read as a measurement.
    public var netWPM: Double? {
        activeMinutes.map { Double(correctWords) / $0 }
    }

    /// Characters typed and kept: typed less deleted. A side figure; speed is counted in words.
    public var netChars: Int { max(0, chars - deleted) }

    /// Words that ended up right: every word typed, less those left misspelt. A word typed wrong
    /// and then corrected is a correct word. Net speed is these per active minute: real words, not
    /// five-character units, and punctuation and spaces do not come into it.
    public var correctWords: Int { max(0, words - wrongWords) }

    /// Share of kept characters that sit in words the dictionary does not know.
    public var unknownWordShare: Double? {
        netChars > 0 ? min(1, Double(wrongChars) / Double(netChars)) : nil
    }

    /// Return presses ÷ active minutes. The speed figure for code, where words mean little.
    public var linesPerMinute: Double? { activeMinutes.map { Double(lines) / $0 } }

    /// 1 − (characters deleted ÷ characters typed), floored at 0.
    public var accuracy: Double? {
        chars > 0 ? max(0, 1 - Double(deleted) / Double(chars)) : nil
    }

    /// Characters deleted ÷ characters typed: how much of what was typed got typed again.
    public var retypeRate: Double? {
        chars > 0 ? Double(deleted) / Double(chars) : nil
    }

    /// Seconds of correcting per active hour.
    public var correctionSecondsPerHour: Double? {
        activeSeconds >= 1 ? correctionSeconds / (activeSeconds / 3600) : nil
    }

    /// Coefficient of variation of inter-key intervals. Lower is steadier.
    public var rhythmCV: Double? {
        guard ikiCount >= 2, ikiSum > 0 else { return nil }
        let n = Double(ikiCount)
        let mean = ikiSum / n
        let variance = max(0, ikiSumSq / n - mean * mean)
        return variance.squareRoot() / mean
    }

    /// Share of key presses that were ⌘ or ⌃ shortcuts.
    public var shortcutRatio: Double? {
        let all = chars + deleted + navKeys + shortcutKeys
        return all > 0 ? Double(shortcutKeys) / Double(all) : nil
    }

    /// Share of keyboard time spent typing, as opposed to navigating.
    public var typingShare: Double? {
        let all = activeSeconds + navSeconds
        return all >= 1 ? activeSeconds / all : nil
    }
}

public struct HourKey: Hashable, Sendable {
    /// Local calendar day, `yyyy-MM-dd`.
    public var day: String
    public var hour: Int
    public var modeID: String

    public init(day: String, hour: Int, modeID: String) {
        self.day = day
        self.hour = hour
        self.modeID = modeID
    }
}

public struct KeyStatKey: Hashable, Sendable {
    public var day: String
    public var modeID: String
    public var keyCode: UInt16
    /// The character the key produced, so layouts and shifted symbols stay distinct.
    public var char: String

    public init(day: String, modeID: String, keyCode: UInt16, char: String) {
        self.day = day
        self.modeID = modeID
        self.keyCode = keyCode
        self.char = char
    }
}

public struct KeyStat: Equatable, Sendable {
    public var presses: Int = 0
    /// Times this was the key meant after a slip: the first key typed once the slip was backspaced.
    public var errors: Int = 0
    /// Correction time those slips cost.
    public var costSeconds: Double = 0

    public init(presses: Int = 0, errors: Int = 0, costSeconds: Double = 0) {
        self.presses = presses
        self.errors = errors
        self.costSeconds = costSeconds
    }

    public var errorRate: Double? { presses > 0 ? Double(errors) / Double(presses) : nil }
}

public struct BigramKey: Hashable, Sendable {
    public var day: String
    /// Two lowercased letters typed one after the other.
    public var bigram: String

    public init(day: String, bigram: String) {
        self.day = day
        self.bigram = bigram
    }
}

public struct BigramStat: Equatable, Sendable {
    public var count: Int = 0
    public var errors: Int = 0
    public var costSeconds: Double = 0
    /// Sum of the time between the two letters.
    public var intervalSeconds: Double = 0

    public init(count: Int = 0, errors: Int = 0, costSeconds: Double = 0, intervalSeconds: Double = 0) {
        self.count = count
        self.errors = errors
        self.costSeconds = costSeconds
        self.intervalSeconds = intervalSeconds
    }

    public var errorRate: Double? { count > 0 ? Double(errors) / Double(count) : nil }
    public var meanInterval: Double? { count > 0 ? intervalSeconds / Double(count) : nil }
}

/// One finished typing burst: when it started, how long it ran, and counts.
public struct BurstRecord: Equatable, Sendable {
    public var start: Date
    public var day: String
    public var duration: Double
    public var modeID: String
    public var chars: Int
    public var deleted: Int
    public var words: Int
    public var cleanWords: Int
    /// Characters in the burst's clean words. See `Totals.cleanChars`.
    public var cleanChars: Int
    /// Characters in words left misspelt. See `Totals.wrongChars`.
    public var wrongChars: Int
    /// Words left misspelt. See `Totals.wrongWords`.
    public var wrongWords: Int

    public init(
        start: Date, day: String, duration: Double, modeID: String,
        chars: Int, deleted: Int, words: Int, cleanWords: Int, cleanChars: Int, wrongChars: Int = 0,
        wrongWords: Int = 0
    ) {
        self.wrongChars = wrongChars
        self.wrongWords = wrongWords
        self.start = start
        self.day = day
        self.duration = duration
        self.modeID = modeID
        self.chars = chars
        self.deleted = deleted
        self.words = words
        self.cleanWords = cleanWords
        self.cleanChars = cleanChars
    }

    public var netWPM: Double? {
        duration > 0 ? Double(max(0, words - wrongWords)) / (duration / 60) : nil
    }
}

/// Aggregates the engine has produced but the store has not yet saved.
public struct PendingDeltas: Sendable {
    public var hourly: [HourKey: Totals] = [:]
    public var keys: [KeyStatKey: KeyStat] = [:]
    public var bigrams: [BigramKey: BigramStat] = [:]
    public var bursts: [BurstRecord] = []
    /// Typing per day, keyboard and layout. Of `Totals`, only active seconds, characters, deleted,
    /// words, clean words, clean characters and lines are filled in.
    public var keyboards: [KeyboardStatKey: Totals] = [:]

    public init() {}

    public var isEmpty: Bool { hourly.isEmpty && keys.isEmpty && bigrams.isEmpty && bursts.isEmpty && keyboards.isEmpty }
}

/// The burst being typed right now, for the menu-bar readout.
public struct LiveBurst: Equatable, Sendable {
    public var duration: Double
    public var chars: Int
    public var words: Int
    public var cleanWords: Int
    public var cleanChars: Int
    public var deleted = 0
    public var wrongChars = 0
    public var wrongWords = 0

    /// True while the burst, typed in a coding or terminal app, looks like code. Words mean little
    /// there, so the live readout shows speed for sentences only.
    public var isCode = false

    public init(
        duration: Double, chars: Int, words: Int, cleanWords: Int, cleanChars: Int,
        deleted: Int = 0, wrongChars: Int = 0, wrongWords: Int = 0, isCode: Bool = false
    ) {
        self.wrongWords = wrongWords
        self.deleted = deleted
        self.wrongChars = wrongChars
        self.isCode = isCode
        self.duration = duration
        self.chars = chars
        self.words = words
        self.cleanWords = cleanWords
        self.cleanChars = cleanChars
    }

    public var netWPM: Double? {
        duration > 0 ? Double(max(0, words - wrongWords)) / (duration / 60) : nil
    }
}
