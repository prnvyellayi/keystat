import Foundation

/// What the desktop widgets draw. The agent writes it to a small file after saving; the widget
/// extension, which cannot open the database, reads that file. Counts and timings only.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// Raised when the layout changes. A reader ignores a file of any other version.
    public static let currentVersion = 1
    /// Days the hour-by-weekday grid and the error keys look back over, today included.
    public static let patternDays = 28
    /// Presses a key needs over that period before its error rate is ranked, as on the dashboard.
    public static let minimumKeyPresses = 20
    public static let errorKeyCount = 3

    public static let fileName = "widget.json"
    /// Where the snapshot lives in an installed copy, relative to the home folder: beside the database.
    public static let defaultHomeRelativePath = "Library/Application Support/Keystat/" + fileName

    public struct Goal: Codable, Equatable, Sendable {
        public var kind: DailyGoal.Kind
        public var target: Int
        /// Today's progress, in minutes or words.
        public var progress: Int
        public var streak: Int

        public init(kind: DailyGoal.Kind, target: Int, progress: Int, streak: Int) {
            self.kind = kind
            self.target = target
            self.progress = progress
            self.streak = streak
        }

        public var isMet: Bool { progress >= target }
        /// Progress as a share of the target, from 0 to 1.
        public var fraction: Double { target > 0 ? min(1, max(0, Double(progress) / Double(target))) : 0 }
    }

    public struct ModeShare: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var rule: WordRule
        public var activeSeconds: Double
        /// Net words per minute, for modes scored in words.
        public var netWPM: Double?
        /// Lines per minute, for modes scored as code.
        public var linesPerMinute: Double?

        public init(id: String, name: String, rule: WordRule, activeSeconds: Double, netWPM: Double? = nil, linesPerMinute: Double? = nil) {
            self.id = id
            self.name = name
            self.rule = rule
            self.activeSeconds = activeSeconds
            self.netWPM = netWPM
            self.linesPerMinute = linesPerMinute
        }
    }

    public struct ErrorKey: Codable, Equatable, Sendable {
        /// The key's printable name: `e`, `;`, `Space`.
        public var label: String
        public var presses: Int
        public var errors: Int

        public init(label: String, presses: Int, errors: Int) {
            self.label = label
            self.presses = presses
            self.errors = errors
        }

        public var errorRate: Double { presses > 0 ? Double(errors) / Double(presses) : 0 }
    }

    public var version = WidgetSnapshot.currentVersion
    public var generatedAt: Date
    /// The local day (`yyyy-MM-dd`) the figures for today belong to.
    public var day: String

    /// Net words per minute today, over the modes scored in words.
    public var sentenceWPM: Double?
    /// Lines per minute today, over the modes scored as code.
    public var codeLinesPerMinute: Double?
    /// Today, all modes.
    public var accuracy: Double?
    /// Active typing today, all modes.
    public var activeSeconds: Double = 0
    /// Nil when no daily goal is set.
    public var goal: Goal?
    /// Active typing minutes for each hour of today, 24 entries.
    public var minutesByHour: [Double] = Array(repeating: 0, count: 24)
    /// Today's modes with at least a second of typing, longest first.
    public var modes: [ModeShare] = []
    /// Active typing minutes over the last `patternDays` days: seven rows, Monday first, each with
    /// 24 hours.
    public var grid: [[Double]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
    /// The keys with the highest error rate over the last `patternDays` days, worst first.
    public var errorKeys: [ErrorKey] = []

    public init(generatedAt: Date, day: String) {
        self.generatedAt = generatedAt
        self.day = day
    }

    /// Whether anything was typed on the snapshot's day.
    public var hasTypingToday: Bool { activeSeconds >= 1 }
    /// Whether the grid holds any typing at all.
    public var hasPatterns: Bool { grid.contains { $0.contains { $0 > 0 } } }
}

// MARK: - Building

extension WidgetSnapshot {
    /// One hour of one day, for the grid.
    public struct HourCell: Equatable, Sendable {
        public var day: String
        public var hour: Int
        public var activeSeconds: Double

        public init(day: String, hour: Int, activeSeconds: Double) {
            self.day = day
            self.hour = hour
            self.activeSeconds = activeSeconds
        }
    }

    /// Builds the snapshot from what the store holds.
    /// - Parameters:
    ///   - todayByMode: today's totals per mode.
    ///   - todayByHour: today's totals per hour, all modes.
    ///   - recentHours: every hour with typing in the last `patternDays` days.
    ///   - recentKeys: per-key counts over the same days; rows for the same character are added up.
    public static func build(
        now: Date, calendar: Calendar = .current,
        todayByMode: [(mode: Mode, totals: Totals)], todayByHour: [Int: Totals], goal: GoalStatus?,
        recentHours: [HourCell], recentKeys: [(char: String, stat: KeyStat)]
    ) -> WidgetSnapshot {
        let clock = DayClock(calendar: calendar)
        var snapshot = WidgetSnapshot(generatedAt: now, day: clock.day(now))

        let split = todayByMode.splitByRule()
        let all = split.sentences + split.code
        snapshot.sentenceWPM = split.sentences.netWPM.map { round($0, 1) }
        snapshot.codeLinesPerMinute = split.code.linesPerMinute.map { round($0, 2) }
        snapshot.accuracy = all.accuracy.map { round($0, 4) }
        snapshot.activeSeconds = round(all.activeSeconds, 1)
        snapshot.goal = goal.map { Goal(kind: $0.goal.kind, target: $0.goal.target, progress: $0.progress, streak: $0.streak) }

        for (hour, totals) in todayByHour where (0..<24).contains(hour) {
            snapshot.minutesByHour[hour] = round(totals.activeSeconds / 60, 2)
        }
        snapshot.modes = todayByMode
            .filter { $0.totals.activeSeconds >= 1 }
            .sorted { ($0.totals.activeSeconds, $1.mode.id) > ($1.totals.activeSeconds, $0.mode.id) }
            .map { entry in
                ModeShare(
                    id: entry.mode.id, name: entry.mode.name, rule: entry.mode.wordRule,
                    activeSeconds: round(entry.totals.activeSeconds, 1),
                    netWPM: entry.mode.wordRule == .dictionary ? entry.totals.netWPM.map { round($0, 1) } : nil,
                    linesPerMinute: entry.mode.wordRule == .token ? entry.totals.linesPerMinute.map { round($0, 2) } : nil
                )
            }

        var rowByDay: [String: Int?] = [:]
        var seconds = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        for cell in recentHours where (0..<24).contains(cell.hour) && cell.activeSeconds > 0 {
            let row: Int?
            if let known = rowByDay[cell.day] {
                row = known
            } else {
                // Calendar weekdays run from 1 for Sunday; the grid runs from 0 for Monday.
                row = clock.date(fromDay: cell.day).map { (calendar.component(.weekday, from: $0) + 5) % 7 }
                rowByDay[cell.day] = row
            }
            if let row { seconds[row][cell.hour] += cell.activeSeconds }
        }
        snapshot.grid = seconds.map { $0.map { round($0 / 60, 2) } }

        var byChar: [String: KeyStat] = [:]
        for entry in recentKeys {
            var stat = byChar[entry.char] ?? KeyStat()
            stat.presses += entry.stat.presses
            stat.errors += entry.stat.errors
            byChar[entry.char] = stat
        }
        snapshot.errorKeys = byChar
            .filter { $0.value.presses >= minimumKeyPresses && $0.value.errors > 0 }
            .map { ErrorKey(label: Format.keyLabel($0.key), presses: $0.value.presses, errors: $0.value.errors) }
            .sorted { ($0.errorRate, $0.presses, $1.label) > ($1.errorRate, $1.presses, $0.label) }
            .prefix(errorKeyCount)
            .map { $0 }
        return snapshot
    }

    private static func round(_ value: Double, _ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (value * scale).rounded() / scale
    }

    /// The snapshot as it should be shown on `today`. Written on an earlier day, its figures for
    /// "today" are yesterday's: they are cleared, and the goal starts from nothing. The grid and
    /// the error keys cover four weeks and are kept.
    public func shown(on today: String) -> WidgetSnapshot {
        guard day != today else { return self }
        var copy = self
        copy.day = today
        copy.sentenceWPM = nil
        copy.codeLinesPerMinute = nil
        copy.accuracy = nil
        copy.activeSeconds = 0
        copy.minutesByHour = Array(repeating: 0, count: 24)
        copy.modes = []
        copy.goal?.progress = 0
        return copy
    }
}

// MARK: - File format

extension WidgetSnapshot {
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Reads a snapshot file. Nil for anything that is not a well-formed snapshot of this version:
    /// the widget then shows that it has nothing, instead of drawing numbers it cannot trust.
    public static func decode(_ data: Data) -> WidgetSnapshot? {
        // A snapshot is a few kilobytes; anything much larger is not one.
        guard data.count <= 256 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data), snapshot.isWellFormed else { return nil }
        return snapshot
    }

    var isWellFormed: Bool {
        func sane(_ value: Double) -> Bool { value.isFinite && value >= 0 }
        func sane(_ value: Double?) -> Bool { value.map { sane($0) } ?? true }
        guard version == Self.currentVersion, day.count == 10 else { return false }
        guard sane(sentenceWPM), sane(codeLinesPerMinute), sane(accuracy), sane(activeSeconds) else { return false }
        guard minutesByHour.count == 24, minutesByHour.allSatisfy({ sane($0) }) else { return false }
        guard grid.count == 7, grid.allSatisfy({ $0.count == 24 && $0.allSatisfy { sane($0) } }) else { return false }
        guard modes.count <= 64, modes.allSatisfy({ sane($0.activeSeconds) && sane($0.netWPM) && sane($0.linesPerMinute) }) else { return false }
        guard errorKeys.count <= Self.errorKeyCount, errorKeys.allSatisfy({ $0.presses > 0 && $0.errors >= 0 && $0.errors <= $0.presses }) else { return false }
        if let goal, goal.target <= 0 || goal.progress < 0 || goal.streak < 0 { return false }
        return true
    }
}

// MARK: - When to write

/// Decides when the agent writes the snapshot: after typing was saved or the day changed, and
/// never more than once a minute.
public struct WidgetSnapshotSchedule: Sendable {
    public static let minimumInterval: TimeInterval = 60

    // True from the start, so the first check writes: a freshly launched agent has a file to offer.
    private var dirty = true
    private var lastAttempt: Date?
    private var lastDay: String?

    public init() {}

    /// Something the snapshot shows has changed: typing was saved, or the goal was edited.
    public mutating func markDirty() { dirty = true }

    public func isDue(now: Date, day: String) -> Bool {
        // A clock set backwards must not hold writing off until it catches up.
        if let lastAttempt, now >= lastAttempt, now.timeIntervalSince(lastAttempt) < Self.minimumInterval { return false }
        return dirty || day != lastDay
    }

    /// Records a write. A failed one stays due, and is tried again after the minimum interval.
    public mutating func attempted(now: Date, day: String, succeeded: Bool) {
        lastAttempt = now
        guard succeeded else { return }
        dirty = false
        lastDay = day
    }
}
