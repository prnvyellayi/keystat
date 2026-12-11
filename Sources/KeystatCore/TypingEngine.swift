import Foundation

/// Decides whether a finished word is a real word. The app backs this with the system spell checker.
public protocol WordChecker {
    func isKnownWord(_ word: String) -> Bool
}

/// Turns key events into counts and timings.
///
/// The engine is the only place typed characters are looked at. It keeps the word being typed in a
/// small buffer until the word is committed, checks it, then zeroes the buffer. Nothing it hands out
/// (`PendingDeltas`, `LiveBurst`) contains text beyond single keys and letter pairs with their counts.
///
/// Not thread-safe: call it from one thread.
public final class TypingEngine {
    /// The longest gap between two keystrokes that still counts as typing.
    public var gapThreshold: TimeInterval

    /// The longest gap between two key events of any kind that still belongs to one working session.
    public var sessionGap: TimeInterval = 300

    /// Set while an input method that composes characters is active. Words are then not counted,
    /// because key presses no longer map to the characters that end up in the text. Speed falls
    /// back to keystrokes: each character keystroke counts as one clean character.
    public var wordLogicPaused = false {
        didSet { if wordLogicPaused { word.wipe(); proseWord.wipe() } }
    }

    /// Asked when a burst in a coding or terminal app ends, with the burst's wall-clock start and
    /// end. `.code` or `.prose` from it overrides what the typing looked like; nil or `.unclear`
    /// leaves the engine's own judgement in place. The owner sets it when something knows better
    /// than the keys do, such as an editor extension that saw where the typing landed.
    public var kindHint: ((_ burstStart: Date, _ burstEnd: Date) -> TypingKind?)?

    /// The keyboard layout in use. The owner sets it and refreshes it when the input source
    /// changes; typing is filed per keyboard and layout beside the hourly totals.
    public var layout: InputLayout?

    /// Set by the owner while the microphone is in use. Typing then counts under its mode as
    /// always, and is also marked as typed during a call.
    public var duringCall = false

    public private(set) var mode: Mode?
    public private(set) var pending = PendingDeltas()

    private let checker: WordChecker
    private var clock: DayClock

    private var burst: Burst?
    private var word = WordBuffer()

    // In coding and terminal apps a burst may be code or sentences (a prompt to an agent, a commit
    // message). Its counts are held in `staged` until the burst ends and can be judged, then filed
    // under the app's mode or under Prompting. Words are counted both ways meanwhile: `word` by the
    // token rule, `proseWord` by the dictionary rule.
    private var staging = false
    private var staged = PendingDeltas()
    private var proseWord = WordBuffer()
    private var proseTally: [HourKey: WordTally] = [:]
    private var proseBoardTally: [KeyboardStatKey: WordTally] = [:]
    private var signals = TypingSignals()
    private var lastJudgement: (kind: TypingKind, uptime: TimeInterval, modeID: String)?

    /// A burst too short to judge takes the verdict of the burst before it, if that ended this recently.
    public static let judgementCarriesSeconds: TimeInterval = 120
    private var hourKey = HourKey(day: "", hour: 0, modeID: "")
    // The keyboard and layout of the key being handled.
    private var boardKey = KeyboardStatKey(day: "", keyboard: nil, layout: nil)

    // True when the last typing key in this burst put a character in the text. A backspace right
    // after one is a slip; a backspace after a pause is editing, and blames no key.
    private var composingCarry = 0
    private var lastWasPress = false
    private var previousLetter: Character?
    private var correction: Correction?
    private var lastNavUptime: TimeInterval?
    // Arrow keys and single deletes pressed one after another, for the shortcut coach.
    private var arrowRun = KeyRunCounter()
    private var deleteRun = KeyRunCounter()
    // Uptime of the last recorded key event of any kind, for working-session time. Kept across mode
    // switches, including time with no mode (an excluded app in front); cleared by `resetSession`.
    private var lastEventUptime: TimeInterval?

    public init(checker: WordChecker, gapThreshold: TimeInterval = 3, calendar: Calendar = .current) {
        self.checker = checker
        self.gapThreshold = gapThreshold
        self.clock = DayClock(calendar: calendar)
    }

    /// The burst in progress, or nil when idle. In a coding or terminal app its word counts follow
    /// what the burst looks like so far.
    public var liveBurst: LiveBurst? {
        burst.map { current in
            let prose = staging && resolvedKind(for: current) == .prose
            return LiveBurst(
                duration: current.duration, chars: current.chars,
                words: prose ? current.prose.words : current.words,
                cleanWords: prose ? current.prose.cleanWords : current.cleanWords,
                cleanChars: prose ? current.prose.cleanChars : current.cleanChars,
                deleted: current.deleted, wrongChars: prose ? current.prose.wrongChars : current.wrongChars,
                wrongWords: prose ? current.prose.wrongWords : current.wrongWords,
                isCode: staging && !prose
            )
        }
    }

    /// Switches mode. Pass nil to stop recording (excluded app, paused). Ends the current burst.
    /// The working session carries on: a glance at an excluded app does not end it.
    public func setMode(_ newMode: Mode?) {
        guard newMode != mode else { return }
        endBurst()
        resetWordContext()
        lastNavUptime = nil
        arrowRun.reset()
        deleteRun.reset()
        mode = newMode
    }

    /// Ends the working session: the gap up to the next key will not count as session time.
    /// For when capture is switched off, as opposed to an excluded app being in front.
    public func resetSession() {
        lastEventUptime = nil
    }

    /// Ends the current burst. The owner calls this once the pause threshold has passed with no key.
    public func endBurst() {
        guard var finished = burst else { return }
        burst = nil
        lastWasPress = false
        previousLetter = nil
        correction = nil
        if staging {
            var kind = resolvedKind(for: finished)
            if let hinted = kindHint?(finished.start, finished.start.addingTimeInterval(finished.duration)), hinted != .unclear {
                kind = hinted
            }
            // Whoever decided, a burst too short to judge that follows soon after inherits it.
            lastJudgement = (kind, finished.lastUptime, finished.modeID)
            file(&finished, asProse: kind == .prose)
        }
        if finished.duration > 0, finished.chars > 0 {
            pending.bursts.append(BurstRecord(
                start: finished.start, day: finished.day, duration: finished.duration, modeID: finished.modeID,
                chars: finished.chars, deleted: finished.deleted, words: finished.words,
                cleanWords: finished.cleanWords, cleanChars: finished.cleanChars, wrongChars: finished.wrongChars,
                wrongWords: finished.wrongWords
            ))
        }
    }

    /// Code or prose for a burst in a coding or terminal app. Never `.unclear`: a burst too short to
    /// judge follows the one just before it, and otherwise counts as what the app is for.
    private func resolvedKind(for burst: Burst) -> TypingKind {
        let kind = signals.kind
        guard kind == .unclear else { return kind }
        if let last = lastJudgement, last.modeID == burst.modeID {
            let since = burst.lastUptime - last.uptime
            if since >= 0, since <= Self.judgementCarriesSeconds { return last.kind }
        }
        return .code
    }

    /// Moves the held-back counts of a finished burst into `pending`, under Prompting if it was prose.
    private func file(_ finished: inout Burst, asProse: Bool) {
        let target = asProse ? Mode.prompting.id : finished.modeID
        for (key, var totals) in staged.hourly {
            if asProse {
                let tally = proseTally[key] ?? WordTally()
                totals.words = tally.words
                totals.cleanWords = tally.cleanWords
                totals.cleanChars = tally.cleanChars
                totals.wrongChars = tally.wrongChars
                totals.wrongWords = tally.wrongWords
            }
            pending.hourly[HourKey(day: key.day, hour: key.hour, modeID: target), default: .zero] += totals
        }
        // Totals per keyboard have no mode; a burst of sentences only changes how its words count.
        for (key, var totals) in staged.keyboards {
            if asProse {
                let tally = proseBoardTally[key] ?? WordTally()
                totals.words = tally.words
                totals.cleanWords = tally.cleanWords
                totals.cleanChars = tally.cleanChars
            }
            pending.keyboards[key, default: .zero] += totals
        }
        for (key, stat) in staged.keys {
            let moved = KeyStatKey(day: key.day, modeID: target, keyCode: key.keyCode, char: key.char)
            pending.keys[moved, default: KeyStat()].presses += stat.presses
            pending.keys[moved, default: KeyStat()].errors += stat.errors
            pending.keys[moved, default: KeyStat()].costSeconds += stat.costSeconds
        }
        for (key, stat) in staged.bigrams {
            pending.bigrams[key, default: BigramStat()].count += stat.count
            pending.bigrams[key, default: BigramStat()].errors += stat.errors
            pending.bigrams[key, default: BigramStat()].costSeconds += stat.costSeconds
            pending.bigrams[key, default: BigramStat()].intervalSeconds += stat.intervalSeconds
        }
        if asProse {
            finished.modeID = target
            finished.words = finished.prose.words
            finished.cleanWords = finished.prose.cleanWords
            finished.cleanChars = finished.prose.cleanChars
            finished.wrongChars = finished.prose.wrongChars
            finished.wrongWords = finished.prose.wrongWords
        }
        staged = PendingDeltas()
        proseTally = [:]
        proseBoardTally = [:]
        signals = TypingSignals()
        staging = false
    }

    /// Typing counts go through here: held back while a burst in a coding or terminal app is being judged.
    private func record(_ change: (inout PendingDeltas) -> Void) {
        if staging { change(&staged) } else { change(&pending) }
    }

    /// Hands over everything not yet saved and forgets it.
    public func drain() -> PendingDeltas {
        let out = pending
        pending = PendingDeltas()
        return out
    }

    public func handle(_ input: KeyInput) {
        guard let mode else { return }
        accountSession(input, mode)
        var kind = KeyKind.classify(input)
        // In token modes Tab accepts a completion or indents: the text it inserts was not typed.
        if kind == .character("\t"), mode.wordRule == .token { kind = .shortcut }
        countRuns(kind, input, mode)
        switch kind {
        case .ignored:
            return
        case .navigation, .shortcut:
            handleNonTyping(kind, input, mode)
        case .character, .backspace:
            handleTyping(kind, input, mode)
        }
    }

    // MARK: - Working session

    /// Adds the gap since the previous recorded key event to session time, in the bucket of this
    /// event. Every key-down counts, including held keys and keys that produce nothing. The gap may
    /// span time with no mode, when nothing was recorded; it goes to the mode of the key that ends it.
    private func accountSession(_ input: KeyInput, _ mode: Mode) {
        defer { lastEventUptime = input.uptime }
        guard let last = lastEventUptime else { return }
        let gap = input.uptime - last
        guard gap >= 0, gap <= sessionGap else { return }
        let (day, hour) = clock.dayHour(input.wall)
        pending.hourly[HourKey(day: day, hour: hour, modeID: mode.id), default: .zero].sessionSeconds += gap
    }

    // MARK: - Runs a shortcut would replace

    /// In modes scored as code, counts long runs of plain arrow keys and of single-character
    /// deletes. Held keys count press by press: a held arrow travelling a line is what ⌘→ replaces.
    /// ⌥ with an arrow or with Delete is the shortcut itself and ends a run, as any other key does.
    /// The counts go straight to the app's mode, like navigation keys; they are not held back
    /// with a burst that may turn out to be sentences.
    private func countRuns(_ kind: KeyKind, _ input: KeyInput, _ mode: Mode) {
        let token = mode.wordRule == .token
        let isArrow = token && kind == .navigation && KeyCode.arrows.contains(input.keyCode) && !input.option
        let isDelete = token && kind == .backspace(word: false)
        if !isArrow { arrowRun.reset() }
        if !isDelete { deleteRun.reset() }
        guard isArrow || isDelete else { return }
        let added = isArrow ? arrowRun.press(at: input.uptime) : deleteRun.press(at: input.uptime)
        guard added.keys > 0 else { return }
        let (day, hour) = clock.dayHour(input.wall)
        let key = HourKey(day: day, hour: hour, modeID: mode.id)
        if isArrow {
            pending.hourly[key, default: .zero].arrowRuns += added.runs
            pending.hourly[key, default: .zero].arrowRunKeys += added.keys
        } else {
            pending.hourly[key, default: .zero].deleteRuns += added.runs
            pending.hourly[key, default: .zero].deleteRunKeys += added.keys
        }
    }

    // MARK: - Navigation and shortcuts

    private func handleNonTyping(_ kind: KeyKind, _ input: KeyInput, _ mode: Mode) {
        let (day, hour) = clock.dayHour(input.wall)
        let key = HourKey(day: day, hour: hour, modeID: mode.id)
        if kind == .shortcut {
            pending.hourly[key, default: .zero].shortcutKeys += 1
        } else {
            pending.hourly[key, default: .zero].navKeys += 1
        }
        if let last = lastNavUptime {
            let gap = input.uptime - last
            if gap >= 0, gap <= gapThreshold {
                pending.hourly[key, default: .zero].navSeconds += gap
            }
        }
        lastNavUptime = input.uptime
        // The cursor may have moved, so the word in progress is no longer known. It is dropped uncounted.
        resetWordContext()
    }

    // MARK: - Typing

    private func handleTyping(_ kind: KeyKind, _ input: KeyInput, _ mode: Mode) {
        if input.isRepeat {
            // A held character key is not typing. A held Delete does remove characters, so it counts.
            guard case .backspace = kind else {
                word.tainted = true
                word.contentUnknown = true
                proseWord.tainted = true
                proseWord.contentUnknown = true
                return
            }
        }
        lastNavUptime = nil
        let (day, hour) = clock.dayHour(input.wall)
        hourKey = HourKey(day: day, hour: hour, modeID: mode.id)
        boardKey = KeyboardStatKey(day: day, keyboard: input.keyboard, layout: layout)

        var gapInBurst: Double?
        if let current = burst {
            let gap = input.uptime - current.lastUptime
            if gap >= 0, gap <= gapThreshold {
                gapInBurst = gap
                account(gap: gap, countsForRhythm: !input.isRepeat)
                burst?.lastUptime = input.uptime
            }
        }
        if gapInBurst == nil {
            endBurst()
            burst = Burst(start: input.wall, day: day, modeID: mode.id, lastUptime: input.uptime)
            staging = mode.wordRule == .token
        }

        switch kind {
        case .character(let character):
            typed(character, keyCode: input.keyCode, gap: gapInBurst, mode: mode)
        case .backspace(let wholeWord):
            backspace(wholeWord: wholeWord)
        default:
            break
        }
    }

    private func account(gap: Double, countsForRhythm: Bool) {
        let key = hourKey
        let board = boardKey
        let current = correction
        let onCall = duringCall
        burst?.duration += gap
        record { deltas in
            deltas.hourly[key, default: .zero].activeSeconds += gap
            if onCall { deltas.hourly[key, default: .zero].callSeconds += gap }
            deltas.keyboards[board, default: .zero].activeSeconds += gap
            if countsForRhythm {
                deltas.hourly[key, default: .zero].ikiCount += 1
                deltas.hourly[key, default: .zero].ikiSum += gap
                deltas.hourly[key, default: .zero].ikiSumSq += gap * gap
            }
            guard let current else { return }
            deltas.hourly[key, default: .zero].correctionSeconds += gap
            if !current.awaitingIntended {
                if let stat = current.key { deltas.keys[stat, default: KeyStat()].costSeconds += gap }
                if let bigram = current.bigram { deltas.bigrams[bigram, default: BigramStat()].costSeconds += gap }
            }
        }
        // Not yet known which key was meant; held until the first retyped character.
        if current?.awaitingIntended == true { correction?.unassignedCost += gap }
    }

    private func typed(_ character: Character, keyCode: UInt16, gap: Double?, mode: Mode) {
        let hour = hourKey
        let board = boardKey
        let composing = wordLogicPaused
        let onCall = duringCall
        let key = KeyStatKey(day: hour.day, modeID: mode.id, keyCode: keyCode, char: String(character))
        burst?.chars += 1
        if composing {
            // Words cannot be told apart while an input method composes, so every five characters
            // stand in for one.
            composingCarry += 1
            if composingCarry == 5 {
                composingCarry = 0
                burst?.words += 1
                burst?.prose.words += 1
                if staging { proseTally[hour, default: WordTally()].words += 1 }
                record { $0.hourly[hour, default: .zero].words += 1 }
            }
            burst?.cleanChars += 1
            burst?.prose.cleanChars += 1
            if staging {
                proseTally[hour, default: WordTally()].cleanChars += 1
                proseBoardTally[board, default: WordTally()].cleanChars += 1
            }
        }
        if staging, !character.isWhitespace {
            signals.nonSpaceChars += 1
            if TypingSignals.isCodeSymbol(character) { signals.codeSymbols += 1 }
        }

        var pair: BigramKey?
        if character.isLetter, let previous = previousLetter, gap != nil {
            pair = BigramKey(day: hour.day, bigram: String(previous).lowercased() + String(character).lowercased())
        }
        record { deltas in
            deltas.hourly[hour, default: .zero].chars += 1
            if onCall { deltas.hourly[hour, default: .zero].callChars += 1 }
            deltas.keyboards[board, default: .zero].chars += 1
            if character == "\n" {
                deltas.hourly[hour, default: .zero].lines += 1
                deltas.keyboards[board, default: .zero].lines += 1
            }
            if composing {
                deltas.hourly[hour, default: .zero].cleanChars += 1
                deltas.keyboards[board, default: .zero].cleanChars += 1
            }
            deltas.keys[key, default: KeyStat()].presses += 1
            if let pair, let gap {
                deltas.bigrams[pair, default: BigramStat()].count += 1
                deltas.bigrams[pair, default: BigramStat()].intervalSeconds += gap
            }
        }
        lastWasPress = true
        previousLetter = character.isLetter ? character : nil

        if var current = correction {
            if current.awaitingIntended {
                // The first character typed after a slip's backspaces is the key that was meant.
                // It carries the error, and so does the pair it forms with the letter left before it.
                current.awaitingIntended = false
                current.key = key
                let cost = current.unassignedCost
                var meant: BigramKey?
                if character.isLetter, let before = word.lastLetter {
                    meant = BigramKey(day: hour.day, bigram: String(before).lowercased() + String(character).lowercased())
                }
                record { deltas in
                    deltas.keys[key, default: KeyStat()].errors += 1
                    deltas.keys[key, default: KeyStat()].costSeconds += cost
                    if let meant {
                        // This use of the pair was not counted above, because the backspace broke the run.
                        deltas.bigrams[meant, default: BigramStat()].count += 1
                        deltas.bigrams[meant, default: BigramStat()].errors += 1
                        deltas.bigrams[meant, default: BigramStat()].costSeconds += cost
                    }
                }
                current.bigram = meant
                current.unassignedCost = 0
            }
            // Each character typed after a backspace run counts as retyping until the deleted amount is replaced.
            current.remaining -= 1
            correction = current.remaining > 0 ? current : nil
        }

        feedWord(character, rule: mode.wordRule)
        if staging { feedProseWord(character) }
    }

    private func backspace(wholeWord: Bool) {
        let removed = wholeWord ? max(word.count, 1) : 1
        let hour = hourKey
        let board = boardKey
        record { deltas in
            deltas.hourly[hour, default: .zero].deleted += removed
            deltas.keyboards[board, default: .zero].deleted += removed
        }
        burst?.deleted += removed

        var current = correction ?? Correction()
        if lastWasPress {
            // A slip: this run of backspaces undoes something just typed. Which key was meant is
            // known only when the retyping starts, so the error is charged then.
            current.awaitingIntended = true
            current.key = nil
            current.bigram = nil
        }
        current.remaining += removed
        correction = current

        lastWasPress = false
        previousLetter = nil
        word.removeLast(removed)
        word.tainted = true
        proseWord.removeLast(removed)
        proseWord.tainted = true
    }

    // MARK: - Words

    private func feedWord(_ character: Character, rule: WordRule) {
        switch rule {
        case .dictionary:
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                word.append(character, kind: .word)
            } else {
                commitWord(rule: rule)
            }
        case .token:
            let kind: WordBuffer.Kind? = character.isWhitespace
                ? nil
                : (character.isLetter || character.isNumber || character == "_" ? .identifier : .symbol)
            if word.isEmpty {
                // Whitespace with nothing pending ends whatever a backspace tainted, as in dictionary mode.
                if kind == nil { word.wipe() }
            } else if kind != word.kind {
                commitWord(rule: rule)
            }
            if let kind { word.append(character, kind: kind) }
        }
    }

    private func commitWord(rule: WordRule) {
        defer { word.wipe() }
        guard !word.isEmpty, !wordLogicPaused else { return }
        if staging, word.kind == .identifier {
            signals.identifiers += 1
            if word.looksLikeCode { signals.codeIdentifiers += 1 }
        }
        // A run of brackets or operators is not a word, and words are what speed counts.
        if word.kind == .symbol { return }
        burst?.words += 1

        // The word as it ended up, after any corrections, is what gets checked. The only copy that
        // leaves the buffer is a temporary string for the dictionary lookup.
        let known = rule != .dictionary || !word.isCheckable || checker.isKnownWord(word.textForLookup())
        // A clean word (the PRD's term) is one typed right first time: known, and never corrected.
        let clean = known && !word.tainted
        let hour = hourKey
        let board = boardKey
        let length = word.count
        record { deltas in
            deltas.hourly[hour, default: .zero].words += 1
            deltas.keyboards[board, default: .zero].words += 1
            if clean {
                deltas.hourly[hour, default: .zero].cleanWords += 1
                deltas.hourly[hour, default: .zero].cleanChars += length
                deltas.keyboards[board, default: .zero].cleanWords += 1
                deltas.keyboards[board, default: .zero].cleanChars += length
            }
            if !known {
                deltas.hourly[hour, default: .zero].wrongChars += length
                deltas.hourly[hour, default: .zero].wrongWords += 1
            }
        }
        if !known {
            burst?.wrongChars += length
            burst?.wrongWords += 1
        }
        if clean {
            burst?.cleanWords += 1
            burst?.cleanChars += length
        }
    }

    /// The same keystrokes read as a sentence, for a burst that may turn out to be prose.
    private func feedProseWord(_ character: Character) {
        if character.isLetter || character.isNumber || character == "'" || character == "’" {
            proseWord.append(character, kind: .word)
            return
        }
        defer { proseWord.wipe() }
        guard !proseWord.isEmpty, !wordLogicPaused else { return }
        let known = !proseWord.isCheckable || checker.isKnownWord(proseWord.textForLookup())
        signals.words += 1
        if known { signals.knownWords += 1 }
        burst?.prose.words += 1
        proseTally[hourKey, default: WordTally()].words += 1
        if !known {
            burst?.prose.wrongChars += proseWord.count
            burst?.prose.wrongWords += 1
            proseTally[hourKey, default: WordTally()].wrongChars += proseWord.count
            proseTally[hourKey, default: WordTally()].wrongWords += 1
        }
        proseBoardTally[boardKey, default: WordTally()].words += 1
        if known, !proseWord.tainted {
            burst?.prose.cleanWords += 1
            burst?.prose.cleanChars += proseWord.count
            proseTally[hourKey, default: WordTally()].cleanWords += 1
            proseTally[hourKey, default: WordTally()].cleanChars += proseWord.count
            proseBoardTally[boardKey, default: WordTally()].cleanWords += 1
            proseBoardTally[boardKey, default: WordTally()].cleanChars += proseWord.count
        }
    }

    private func resetWordContext() {
        word.wipe()
        proseWord.wipe()
        lastWasPress = false
        previousLetter = nil
        correction = nil
    }
}

private struct Burst {
    var start: Date
    var day: String
    var modeID: String
    var lastUptime: TimeInterval
    var duration: Double = 0
    var chars = 0
    var deleted = 0
    var words = 0
    var cleanWords = 0
    var cleanChars = 0
    var wrongChars = 0
    var wrongWords = 0
    /// The same burst counted by the dictionary rule, in case it turns out to be prose.
    var prose = WordTally()
}

private struct WordTally {
    var words = 0
    var cleanWords = 0
    var cleanChars = 0
    var wrongChars = 0
    var wrongWords = 0
}

private struct Correction {
    /// Characters still to be retyped before the correction is over.
    var remaining = 0
    /// A slip was backspaced and the key that was meant has not been typed yet.
    var awaitingIntended = false
    /// Correction time spent before the intended key was known.
    var unassignedCost = 0.0
    /// The intended key and pair, once known. They take the rest of the correction time.
    var key: KeyStatKey?
    var bigram: BigramKey?
}

/// The word being typed. Held in memory only until it is committed, then overwritten with zeros.
///
/// The zeroing covers this buffer. The temporary `String` made for a dictionary lookup is released
/// straight after the lookup but Swift does not let us zero its storage.
private struct WordBuffer {
    enum Kind { case word, identifier, symbol }

    private static let capacity = 64
    private var scalars: [Unicode.Scalar] = {
        var storage: [Unicode.Scalar] = []
        storage.reserveCapacity(WordBuffer.capacity)
        return storage
    }()

    private(set) var kind: Kind?
    /// Set by a backspace, a held key or an overlong word. A tainted word is never clean.
    var tainted = false
    /// The buffer no longer holds the whole word: a backspace reached back past its start, a key
    /// was held down, or it overflowed. Such a word cannot be checked, so it is not called misspelt.
    var contentUnknown = false

    /// Worth asking the dictionary about: its content is known and it is an ordinary word, not a
    /// number, something with digits in it, or a short all-capitals abbreviation.
    var isCheckable: Bool {
        if contentUnknown || scalars.isEmpty { return false }
        if scalars.contains(where: { $0.properties.numericType != nil }) { return false }
        let letters = scalars.filter { $0.properties.isAlphabetic }
        if letters.count >= 2, letters.count <= 6, letters.allSatisfy({ $0.properties.isUppercase }) { return false }
        return true
    }

    var isEmpty: Bool { scalars.isEmpty }
    var count: Int { scalars.count }
    var isNumeric: Bool { scalars.allSatisfy { $0.properties.numericType != nil } }
    /// Shaped like an identifier and not like a word: snake_case, camelCase, or letters mixed with digits.
    var looksLikeCode: Bool {
        var letters = false, digits = false, lower = false, innerUpper = false
        for (index, scalar) in scalars.enumerated() {
            if scalar == "_" { return true }
            if scalar.properties.numericType != nil { digits = true }
            if scalar.properties.isAlphabetic { letters = true }
            if scalar.properties.isLowercase { lower = true }
            if index > 0, scalar.properties.isUppercase { innerUpper = true }
        }
        return (letters && digits) || (lower && innerUpper)
    }

    /// The last character still in the word, if it is a letter.
    var lastLetter: Character? {
        scalars.last.map(Character.init).flatMap { $0.isLetter ? $0 : nil }
    }

    mutating func append(_ character: Character, kind: Kind) {
        self.kind = kind
        for scalar in character.unicodeScalars {
            guard scalars.count < Self.capacity else {
                tainted = true
                contentUnknown = true
                return
            }
            scalars.append(scalar)
        }
    }

    mutating func removeLast(_ n: Int) {
        // Deleting more than the buffer holds reaches into text typed before this word began.
        if n > scalars.count || scalars.isEmpty { contentUnknown = true }
        for _ in 0..<min(n, scalars.count) {
            scalars[scalars.count - 1] = "\0"
            scalars.removeLast()
        }
        if scalars.isEmpty { kind = nil }
    }

    func textForLookup() -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view).trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
    }

    mutating func wipe() {
        for index in scalars.indices { scalars[index] = "\0" }
        scalars.removeAll(keepingCapacity: true)
        kind = nil
        tainted = false
        contentUnknown = false
    }
}
