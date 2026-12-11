import AppKit
import KeystatCore
import KeystatStore
import SwiftUI

/// The state of a practice sitting: which pairs, the line in front, and how the attempt stands.
///
/// The attempt is the one piece of typed text the dashboard ever holds. It lives in memory while a
/// line is being typed, is compared with the line, and is cleared when the line ends. Only counts
/// and seconds are stored. Main thread only.
public final class PracticeSession: ObservableObject {
    @Published public private(set) var pairs: [(bigram: String, stat: BigramStat)] = []
    @Published public private(set) var index = 0
    @Published public private(set) var drill: Drill?
    /// What is in the text field. Bound to it; every change goes through `attemptChanged`.
    @Published public var attempt = ""
    @Published public private(set) var score: DrillScore?
    /// The line just finished, shown until the next one is under way.
    @Published public private(set) var lastResult: (pair: String, stat: PracticeStat)?
    @Published public private(set) var today = PracticeStat()
    @Published public private(set) var transfer: [PracticeTransfer] = []
    /// False when the person's own rules assign Keystat's window to a mode: practice would then be
    /// captured as real work, so drills are not offered.
    @Published public private(set) var ownWindowExcluded = true
    @Published public private(set) var usesWordList = true
    @Published public private(set) var errorMessage: String?

    private let store: Store
    private let now: () -> Date
    private let wordListPath: String
    private var vocabulary: [String]?
    private var startedAt: Date?
    private var previousLength = 0
    private var keystrokes = 0
    private var errors = 0
    /// Lines finished per pair in this sitting, so each new line for a pair is a different one.
    private var rounds: [String: Int] = [:]

    public init(store: Store, now: @escaping () -> Date = Date.init, wordListPath: String = DrillBuilder.defaultWordListPath) {
        self.store = store
        self.now = now
        self.wordListPath = wordListPath
    }

    private var day: String { DayClock().day(now()) }

    /// Reads the pairs to practise and the carry-over table, and puts the first line in front.
    /// Called when the Practice section appears; a line already being typed is left alone.
    public func prepare() {
        do {
            ownWindowExcluded = try store.loadSettings().rules.resolve(bundleID: ModeRules.ownBundleID) == .excluded
            try reloadResults()
            guard startedAt == nil else { return }
            pairs = try store.pairsToPractise(now: now())
            if vocabulary == nil {
                // Only words holding one of the pairs are kept: the whole list is a few megabytes.
                let wanted = pairs.map(\.bigram)
                let all = DrillBuilder.systemVocabulary(path: wordListPath)
                usesWordList = !all.isEmpty
                vocabulary = all.filter { word in wanted.contains { word.contains($0) } }
            }
            index = min(index, max(0, pairs.count - 1))
            loadDrill()
            errorMessage = nil
        } catch {
            errorMessage = "Could not read the database: \(error)"
        }
    }

    private func reloadResults() throws {
        today = try store.practiceTotals(in: .today(now: now()))
        transfer = try store.practiceTransfer(now: now())
    }

    private func loadDrill() {
        resetAttempt()
        guard ownWindowExcluded, pairs.indices.contains(index) else {
            drill = nil
            return
        }
        let pair = pairs[index].bigram
        // The day and how many lines this pair has had: the same sitting replays the same lines.
        let dayNumber = UInt64(day.filter(\.isNumber)) ?? 0
        drill = DrillBuilder.drill(pair: pair, vocabulary: vocabulary ?? [], seed: dayNumber &* 1000 &+ UInt64(rounds[pair] ?? 0))
    }

    private func resetAttempt() {
        attempt = ""
        score = nil
        startedAt = nil
        previousLength = 0
        keystrokes = 0
        errors = 0
    }

    /// Scores the attempt after the text field changed, and files the line once it is complete.
    public func attemptChanged() {
        guard let drill else { return }
        let target = drill.text
        let time = now()
        if attempt.isEmpty, startedAt == nil { return }
        if startedAt == nil { startedAt = time }
        let length = min(attempt.count, target.count)
        if length > previousLength {
            keystrokes += length - previousLength
            errors += DrillScorer.newErrors(target: target, attempt: attempt, previousLength: previousLength)
        }
        previousLength = length
        let current = DrillScorer.score(target: target, attempt: attempt, seconds: time.timeIntervalSince(startedAt ?? time))
        score = current
        guard current.isComplete else { return }

        let stat = PracticeStat(drills: 1, chars: keystrokes, errors: errors, seconds: current.seconds)
        do {
            try store.addPractice(day: day, pair: drill.pair, stat)
            try reloadResults()
            errorMessage = nil
        } catch {
            errorMessage = "Could not save the drill: \(error)"
        }
        lastResult = (drill.pair, stat)
        rounds[drill.pair, default: 0] += 1
        index = pairs.isEmpty ? 0 : (index + 1) % pairs.count
        loadDrill()
    }

    /// Moves to another pair without filing the line in front.
    public func select(_ newIndex: Int) {
        guard pairs.indices.contains(newIndex) else { return }
        index = newIndex
        loadDrill()
    }
}

struct PracticeView: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var session: PracticeSession
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Practice").font(.title2.weight(.semibold))
            Text("Short drills built from the five letter pairs that cost you the most time in the last 7 days. You type them here, in Keystat's own window, which is never captured, so practice and real work are never mixed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = session.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }

            if !session.ownWindowExcluded {
                Label("Your app rules assign Keystat's own window to a mode, so practice typed here would be counted as real work. Drills are off until you reset it: keystat modes reset app.keystat.Keystat",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if session.pairs.isEmpty {
                EmptyNote(text: "No letter pair has at least \(DrillBuilder.minimumPairCount) uses and one error in the last 7 days, so there is nothing to build drills from yet.")
            } else {
                drillCard
            }

            Card(title: "Is it carrying over?") {
                TransferTable(rows: session.transfer)
            }
        }
        .onAppear {
            session.prepare()
            fieldFocused = true
        }
    }

    @ViewBuilder private var drillCard: some View {
        Card(title: "Drill") {
            HStack(spacing: 8) {
                ForEach(Array(session.pairs.enumerated()), id: \.element.bigram) { index, pair in
                    Button {
                        session.select(index)
                        fieldFocused = true
                    } label: {
                        VStack(spacing: 2) {
                            Text(pair.bigram).font(.body.monospaced().weight(.semibold))
                            Text("\(Format.duration(pair.stat.costSeconds)) lost").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        .background(index == session.index ? Color.accentColor.opacity(0.22) : Color.gray.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            if let drill = session.drill {
                Text(Self.marked(drill.text, score: session.score))
                    .font(.system(size: 20, design: .monospaced))
                    .padding(.vertical, 6)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                TextField("Type the line above", text: $session.attempt)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 18, design: .monospaced))
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .onChange(of: session.attempt) { _, _ in session.attemptChanged() }
                HStack(spacing: 12) {
                    StatTile(label: "Speed", value: Format.wpm(session.score?.wpm), unit: "wpm",
                             note: "Characters ÷ 5, per minute since the first key")
                    StatTile(label: "Accuracy", value: Format.percent(session.score?.accuracy, digits: 0),
                             note: "Characters matching the line at their position")
                    StatTile(label: "Wrong now", value: "\(session.score?.wrongPositions.count ?? 0)",
                             note: "Marked in red above")
                    StatTile(label: "Today", value: "\(session.today.drills)", unit: session.today.drills == 1 ? "line" : "lines",
                             note: session.today.drills > 0 ? "\(Format.wpm(session.today.wpm)) wpm, \(Format.percent(session.today.accuracy, digits: 0)) accurate" : "None finished yet")
                }
                .fixedSize(horizontal: false, vertical: true)
                if let last = session.lastResult {
                    Text("Last line (\(last.pair)): \(Format.wpm(last.stat.wpm)) wpm, \(last.stat.errors) wrong of \(last.stat.chars) characters, \(Format.duration(last.stat.seconds)).")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text((drill.usesPatterns
                        ? (session.usesWordList ? "The word list has too few words with this pair, so made-up patterns fill the line. " : "The system word list (\(DrillBuilder.defaultWordListPath)) is missing, so the line is made-up patterns around the pair. ")
                        : "")
                     + "The line is done when you have typed as many characters as it holds; the next pair follows. Only counts and seconds are saved, never what you typed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The line with the typed part coloured: matching characters plain, wrong ones red, the rest dim.
    static func marked(_ target: String, score: DrillScore?) -> AttributedString {
        let wrong = Set(score?.wrongPositions ?? [])
        let typed = score?.typed ?? 0
        var result = AttributedString()
        for (index, character) in target.enumerated() {
            // A wrong space would be invisible, so it is drawn as a mark.
            var piece = AttributedString(String(wrong.contains(index) && character == " " ? "␣" : character))
            if wrong.contains(index) {
                piece.foregroundColor = .white
                piece.backgroundColor = .red
            } else if index < typed {
                piece.foregroundColor = .primary
            } else {
                piece.foregroundColor = .secondary
                if index == typed { piece.underlineStyle = .single }
            }
            result.append(piece)
        }
        return result
    }
}

/// Real-work error rates of practised pairs, before the first practice and since.
struct TransferTable: View {
    let rows: [PracticeTransfer]

    private func rate(_ stat: BigramStat) -> String {
        stat.count > 0 ? "\(Format.percent(stat.errorRate)) of \(stat.count)" : "no uses"
    }

    var body: some View {
        if rows.isEmpty {
            EmptyNote(text: "Nothing practised yet. Once you finish a drill, this compares each practised pair's error rate in real work before and after.")
        } else {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                GridRow { Text("Pair"); Text("First practised"); Text("Lines"); Text("\(PracticeTransfer.daysBefore) days before"); Text("Days since"); Text("Reading") }
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(rows, id: \.pair) { row in
                    GridRow {
                        Text(row.pair).font(.body.monospaced().weight(.semibold))
                        Text(row.firstPracticeDay).monospacedDigit()
                        Text("\(row.practice.drills)").monospacedDigit()
                        Text(rate(row.before)).monospacedDigit()
                        Text(rate(row.since)).monospacedDigit()
                        Text(row.readingText).foregroundStyle(row.reading == .notEnoughUses ? .secondary : .primary)
                    }
                }
            }
            Text("Error rates are slips per use of the pair in real work, not in drills. The day of the first practice is in neither column.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Text(PracticeTransfer.caveat)
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
