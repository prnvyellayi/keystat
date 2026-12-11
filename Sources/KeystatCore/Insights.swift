import Foundation

public enum Insights {
    /// Bursts shorter than this say little about speed and are left out of the median.
    public static let minimumBurstSeconds = 5.0

    /// Median net WPM across bursts, so one lucky run does not set the number.
    public static func medianBurstNetWPM(_ bursts: [BurstRecord]) -> Double? {
        let speeds = bursts
            .filter { $0.duration >= minimumBurstSeconds }
            .compactMap(\.netWPM)
            .sorted()
        guard !speeds.isEmpty else { return nil }
        let mid = speeds.count / 2
        return speeds.count % 2 == 1 ? speeds[mid] : (speeds[mid - 1] + speeds[mid]) / 2
    }

    /// Median length of bursts in seconds, counting every burst however short.
    public static func medianBurstSeconds(_ bursts: [BurstRecord]) -> Double? {
        let lengths = bursts.map(\.duration).sorted()
        guard !lengths.isEmpty else { return nil }
        let mid = lengths.count / 2
        return lengths.count % 2 == 1 ? lengths[mid] : (lengths[mid - 1] + lengths[mid]) / 2
    }

    public struct PeakWindow: Equatable, Sendable {
        /// First hour of the window, 0 to 23.
        public var startHour: Int
        /// Hour the window ends at, exclusive. Can be 24.
        public var endHour: Int
        public var netWPM: Double
        public var overallNetWPM: Double
        /// How much faster the window is than the overall figure, as a fraction (0.18 is 18%).
        public var uplift: Double { overallNetWPM > 0 ? netWPM / overallNetWPM - 1 : 0 }
    }

    /// Days of data needed before peak hours mean anything.
    public static let peakMinimumDays = 7
    /// Active typing a window needs across the period to be considered.
    public static let peakMinimumWindowSeconds = 20.0 * 60

    /// The two-hour window with the highest net WPM, if there is enough data to say.
    public static func peakWindow(byHour: [Int: Totals], daysWithData: Int) -> PeakWindow? {
        guard daysWithData >= peakMinimumDays else { return nil }
        let overall = byHour.values.reduce(Totals.zero, +)
        guard let overallWPM = overall.netWPM, overallWPM > 0 else { return nil }
        var best: PeakWindow?
        for start in 0..<23 {
            let window = (byHour[start] ?? .zero) + (byHour[start + 1] ?? .zero)
            guard window.activeSeconds >= peakMinimumWindowSeconds, let wpm = window.netWPM else { continue }
            if best == nil || wpm > best!.netWPM {
                best = PeakWindow(startHour: start, endHour: start + 2, netWPM: wpm, overallNetWPM: overallWPM)
            }
        }
        guard let best, best.uplift > 0 else { return nil }
        return best
    }
}

extension Sequence where Element == (mode: Mode, totals: Totals) {
    /// Typing split into sentences (scored in words) and code (scored in lines).
    public func splitByRule() -> (sentences: Totals, code: Totals) {
        var sentences = Totals.zero, code = Totals.zero
        for entry in self {
            if entry.mode.wordRule == .token { code += entry.totals } else { sentences += entry.totals }
        }
        return (sentences, code)
    }
}

public enum Format {
    /// `1h 42m`, `12m`, `45s`.
    public static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total >= 3600 { return "\(total / 3600)h \(String(format: "%02d", total % 3600 / 60))m" }
        if total >= 60 { return "\(total / 60)m" }
        return "\(total)s"
    }

    /// Lines per minute, to one decimal: `4.2`.
    public static func linesPerMinute(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "–"
    }

    /// The speed figure that suits a mode: lines per minute for code, net words per minute for sentences.
    public static func speed(_ totals: Totals, rule: WordRule) -> String {
        switch rule {
        case .token: return "\(linesPerMinute(totals.linesPerMinute)) lines/min"
        case .dictionary: return "\(wpm(totals.netWPM)) wpm"
        }
    }

    public static func wpm(_ value: Double?) -> String {
        value.map { String(Int($0.rounded())) } ?? "–"
    }

    public static func percent(_ fraction: Double?, digits: Int = 1) -> String {
        fraction.map { String(format: "%.\(digits)f%%", $0 * 100) } ?? "–"
    }

    public static func hour(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    /// A printable name for a key's character.
    public static func keyLabel(_ char: String) -> String {
        switch char {
        case " ": return "Space"
        case "\n": return "Return"
        case "\t": return "Tab"
        default: return char
        }
    }

    /// Parses `90s`, `45m`, `1h`, `2h30m` or a bare number of minutes.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if let minutes = Double(trimmed) { return minutes > 0 ? minutes * 60 : nil }
        var total = 0.0
        var number = ""
        for character in trimmed {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            guard let value = Double(number) else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
            number = ""
        }
        guard number.isEmpty, total > 0 else { return nil }
        return total
    }
}
