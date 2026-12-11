import Foundation

/// Counts presses of one kind of key that follow each other closely, for the shortcut coach.
///
/// A run is `minimumLength` or more presses in a row, each less than `maximumGap` after the one
/// before. The owner resets the counter when any other key is pressed.
public struct KeyRunCounter: Equatable, Sendable {
    public static let minimumLength = 6
    public static let maximumGap: TimeInterval = 1

    private var length = 0
    private var last: TimeInterval?

    public init() {}

    /// Records a press at `uptime`, seconds on a monotonic clock. Returns what to add to the
    /// totals: one run and its first six presses when the run reaches six, then one press for
    /// each further press of the same run.
    public mutating func press(at uptime: TimeInterval) -> (runs: Int, keys: Int) {
        if let last, uptime >= last, uptime - last < Self.maximumGap {
            length += 1
        } else {
            length = 1
        }
        last = uptime
        if length == Self.minimumLength { return (1, Self.minimumLength) }
        return (0, length > Self.minimumLength ? 1 : 0)
    }

    public mutating func reset() {
        length = 0
        last = nil
    }
}

/// What the shortcut coach has to say about a period, from counts alone.
public enum ShortcutCoach {
    private static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n == 1 ? singular : plural)"
    }

    /// One line per habit a shortcut would replace. Empty when there is nothing to say.
    public static func lines(_ totals: Totals) -> [String] {
        var lines: [String] = []
        if totals.arrowRuns > 0 {
            lines.append("\(count(totals.arrowRuns, "long arrow run", "long arrow runs")) (\(count(totals.arrowRunKeys, "press", "presses"))): ⌥← and ⌥→ jump a word, ⌘← and ⌘→ a line.")
        }
        if totals.deleteRuns > 0 {
            lines.append("\(count(totals.deleteRuns, "long delete run", "long delete runs")) (\(count(totals.deleteRunKeys, "press", "presses"))): ⌥⌫ deletes a word, ⌘⌫ the line.")
        }
        return lines
    }
}
