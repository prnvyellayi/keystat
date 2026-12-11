import Foundation

/// What the shareable weekly card shows, and nothing more: totals for one week and the split of
/// active time by mode. It has no field for keys, letter pairs, apps or hours of the day, so the
/// card cannot show them.
public struct ShareCard: Equatable, Sendable {
    public struct ModeShare: Equatable, Sendable {
        /// A built-in mode's id, or `customID` for every mode the person made themselves.
        public var id: String
        public var name: String
        public var activeSeconds: Double
    }

    /// Modes the person named themselves are shown together under this label: a name they chose
    /// (a client, a project) could say something about what they were writing.
    public static let customID = "custom"
    public static let customName = "Custom"

    public var week: DayRange
    public var activeSeconds: Double
    /// Nil when no sentences were typed in the week.
    public var sentenceNetWPM: Double?
    /// Nil when no code was typed in the week.
    public var codeLinesPerMinute: Double?
    public var accuracy: Double?
    /// Longest first. Modes with no active time are left out.
    public var modes: [ModeShare]

    public var hasData: Bool { activeSeconds > 0 }

    /// `byMode` is the week's totals per mode id.
    public init(report: WeeklyReport, byMode: [String: Totals]) {
        week = report.week
        activeSeconds = report.hasData ? (report.activeSeconds.value ?? 0) : 0
        sentenceNetWPM = report.sentenceNetWPM.value
        codeLinesPerMinute = report.codeLinesPerMinute.value
        accuracy = report.accuracy.value

        var seconds: [String: Double] = [:]
        for (id, totals) in byMode where totals.activeSeconds > 0 {
            let builtIn = Mode.builtIn.contains { $0.id == id }
            seconds[builtIn ? id : Self.customID, default: 0] += totals.activeSeconds
        }
        modes = seconds
            .map { id, value in
                ModeShare(id: id, name: Mode.builtIn.first { $0.id == id }?.name ?? Self.customName, activeSeconds: value)
            }
            .sorted { ($0.activeSeconds, $1.id) > ($1.activeSeconds, $0.id) }
    }

    /// The share of the week's active time a mode took, 0 to 1.
    public func fraction(_ mode: ModeShare) -> Double {
        let total = modes.reduce(0) { $0 + $1.activeSeconds }
        return total > 0 ? mode.activeSeconds / total : 0
    }
}
