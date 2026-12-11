import Foundation

/// One week of typing set against the week before it, with a single tip.
public struct WeeklyReport: Equatable, Sendable {
    /// One day's typing, split into sentences (scored in words) and code (scored in lines).
    public struct Day: Equatable, Sendable {
        public var day: String
        public var sentences: Totals
        public var code: Totals

        public init(day: String, sentences: Totals = .zero, code: Totals = .zero) {
            self.day = day
            self.sentences = sentences
            self.code = code
        }

        public var all: Totals { sentences + code }
    }

    /// A figure for the week and the same figure for the week before. Either can be unknown.
    public struct Metric: Equatable, Sendable {
        public var value: Double?
        public var previous: Double?

        public init(value: Double?, previous: Double?) {
            self.value = value
            self.previous = previous
        }

        /// This week minus the week before, in the figure's own unit.
        public var change: Double? {
            guard let value, let previous else { return nil }
            return value - previous
        }

        /// The change as a fraction of the week before (0.12 is 12% more).
        public var relativeChange: Double? {
            guard let value, let previous, previous > 0 else { return nil }
            return value / previous - 1
        }
    }

    public struct BestDay: Equatable, Sendable {
        public var day: String
        /// Net words per minute in sentences, or lines per minute when `isCode`.
        public var speed: Double
        public var isCode: Bool
    }

    public struct CostlyPair: Equatable, Sendable {
        public var bigram: String
        public var errors: Int
        public var count: Int
        public var costSeconds: Double
    }

    public enum Tip: Equatable, Sendable {
        /// Accuracy is down on the week before, by this many percentage points.
        case accuracyFell(points: Double)
        case costlyPair(bigram: String, costSeconds: Double)
        case peakHours(startHour: Int, endHour: Int, uplift: Double)

        public var text: String {
            switch self {
            case .accuracyFell(let points):
                return "Accuracy fell \(String(format: "%.1f", points)) points on the week before. Slowing down a little usually costs less time than the corrections do."
            case .costlyPair(let bigram, let costSeconds):
                return "Slips on \"\(bigram)\" cost you \(Format.duration(costSeconds)) last week. Type that pair slowly a few times a day until it stops catching you."
            case .peakHours(let startHour, let endHour, let uplift):
                return "You type \(Int((uplift * 100).rounded()))% faster between \(Format.hour(startHour)) and \(Format.hour(endHour)). Keep that window for the writing that matters most."
            }
        }
    }

    /// An accuracy drop of at least this much (2 percentage points) earns the accuracy tip.
    public static let accuracyDropForTip = 0.02
    /// A letter pair must cost more than this in the week to earn the pair tip.
    public static let pairCostForTip = 30.0
    /// A day needs this much active typing to be called the best day.
    public static let bestDayMinimumSeconds = 5.0 * 60
    /// A pair needs this many uses, and at least one error, to be named.
    public static let pairMinimumCount = 5

    /// The week reported on, Monday to Sunday.
    public var week: DayRange
    public var previousWeek: DayRange
    /// False when nothing was typed in the week; the other figures are then empty.
    public var hasData: Bool
    /// Active typing time in seconds.
    public var activeSeconds: Metric
    public var sentenceNetWPM: Metric
    public var codeLinesPerMinute: Metric
    /// Accuracy over everything typed, as a fraction.
    public var accuracy: Metric
    /// Net speed of a typical burst of sentences.
    public var medianBurstNetWPM: Metric
    public var bestDay: BestDay?
    /// Nil until there is enough data to name a window.
    public var peak: Insights.PeakWindow?
    public var costliestPair: CostlyPair?
    public var tip: Tip?

    /// The last complete Monday-to-Sunday week before `now`, and the week before that.
    public static func lastCompleteWeek(now: Date = Date(), calendar: Calendar = .current) -> (week: DayRange, previous: DayRange) {
        let clock = DayClock(calendar: calendar)
        let today = calendar.startOfDay(for: now)
        // Weekday 1 is Sunday, so Monday is 2.
        let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        func day(_ offset: Int) -> String {
            clock.day(calendar.date(byAdding: .day, value: offset - sinceMonday, to: today) ?? today)
        }
        return (DayRange(from: day(-7), to: day(-1)), DayRange(from: day(-14), to: day(-8)))
    }

    /// Builds the report. `days` and `bursts` belong to the week, `previousDays` and
    /// `previousBursts` to the week before; `pairs` are the week's letter pairs. `peak` is passed
    /// in already judged for enough data.
    public init(
        week: DayRange, previousWeek: DayRange,
        days: [Day], previousDays: [Day],
        bursts: [BurstRecord], previousBursts: [BurstRecord],
        peak: Insights.PeakWindow?, pairs: [(bigram: String, stat: BigramStat)]
    ) {
        self.week = week
        self.previousWeek = previousWeek
        let sentences = days.reduce(Totals.zero) { $0 + $1.sentences }
        let code = days.reduce(Totals.zero) { $0 + $1.code }
        let previousSentences = previousDays.reduce(Totals.zero) { $0 + $1.sentences }
        let previousCode = previousDays.reduce(Totals.zero) { $0 + $1.code }
        let all = sentences + code
        let previousAll = previousSentences + previousCode

        hasData = !all.isEmpty
        activeSeconds = Metric(value: all.activeSeconds, previous: previousAll.isEmpty ? nil : previousAll.activeSeconds)
        sentenceNetWPM = Metric(
            value: sentences.isEmpty ? nil : sentences.netWPM, previous: previousSentences.isEmpty ? nil : previousSentences.netWPM
        )
        codeLinesPerMinute = Metric(
            value: code.isEmpty ? nil : code.linesPerMinute, previous: previousCode.isEmpty ? nil : previousCode.linesPerMinute
        )
        accuracy = Metric(value: all.accuracy, previous: previousAll.accuracy)
        medianBurstNetWPM = Metric(
            value: Insights.medianBurstNetWPM(bursts), previous: Insights.medianBurstNetWPM(previousBursts)
        )

        // The best day is the fastest in sentences; a week of nothing but code is judged in lines.
        func fastest(_ part: (Day) -> Totals, _ speed: (Totals) -> Double?, isCode: Bool) -> BestDay? {
            days.compactMap { day -> BestDay? in
                let totals = part(day)
                guard totals.activeSeconds >= Self.bestDayMinimumSeconds, let value = speed(totals) else { return nil }
                return BestDay(day: day.day, speed: value, isCode: isCode)
            }
            // The earlier day wins a tie, so the answer does not depend on the order of `days`.
            .max { ($0.speed, $1.day) < ($1.speed, $0.day) }
        }
        bestDay = fastest({ $0.sentences }, { $0.netWPM }, isCode: false) ?? fastest({ $0.code }, { $0.linesPerMinute }, isCode: true)

        self.peak = hasData ? peak : nil
        costliestPair = pairs
            .filter { $0.stat.count >= Self.pairMinimumCount && $0.stat.errors > 0 }
            .max { ($0.stat.costSeconds, $1.bigram) < ($1.stat.costSeconds, $0.bigram) }
            .map { CostlyPair(bigram: $0.bigram, errors: $0.stat.errors, count: $0.stat.count, costSeconds: $0.stat.costSeconds) }

        // Exactly one tip, by a fixed order: falling accuracy, then a costly pair, then peak hours.
        if !hasData {
            tip = nil
        } else if let change = accuracy.change,
                  // Judged at the precision shown, a tenth of a point, so the tip agrees with the figures beside it.
                  (-change * 1000).rounded() >= (Self.accuracyDropForTip * 1000).rounded() {
            tip = .accuracyFell(points: (-change * 1000).rounded() / 10)
        } else if let pair = costliestPair, pair.costSeconds > Self.pairCostForTip {
            tip = .costlyPair(bigram: pair.bigram, costSeconds: pair.costSeconds)
        } else if let peak = self.peak {
            tip = .peakHours(startHour: peak.startHour, endHour: peak.endHour, uplift: peak.uplift)
        } else {
            tip = nil
        }
    }
}

/// The report as labelled lines, the same in the CLI and the dashboard.
public enum ReportText {
    /// The change in brackets. A change that rounds to nothing reads as "same", not "0".
    private static func note(_ change: String?) -> String {
        guard let change else { return "" }
        guard change.hasPrefix("+") || change.hasPrefix("-") else { return " (same as the week before)" }
        return " (\(change) on the week before)"
    }

    public static func lines(_ report: WeeklyReport) -> [(label: String, value: String)] {
        guard report.hasData else { return [] }
        var lines: [(label: String, value: String)] = []
        lines.append(("Active typing", Format.duration(report.activeSeconds.value ?? 0)
            + note(report.activeSeconds.relativeChange.map { Format.signed($0 * 100) + "%" })))
        if report.sentenceNetWPM.value != nil {
            lines.append(("Sentences", "\(Format.wpm(report.sentenceNetWPM.value)) wpm net"
                + note(report.sentenceNetWPM.change.map { Format.signed($0) + " wpm" })))
        }
        if report.codeLinesPerMinute.value != nil {
            lines.append(("Code", "\(Format.linesPerMinute(report.codeLinesPerMinute.value)) lines/min"
                + note(report.codeLinesPerMinute.change.map { Format.signed($0, digits: 1) })))
        }
        lines.append(("Accuracy", Format.percent(report.accuracy.value)
            + note(report.accuracy.change.map { Format.signed($0 * 100, digits: 1) + " points" })))
        if report.medianBurstNetWPM.value != nil {
            lines.append(("Typical burst", "\(Format.wpm(report.medianBurstNetWPM.value)) wpm net"
                + note(report.medianBurstNetWPM.change.map { Format.signed($0) + " wpm" })))
        }
        if let best = report.bestDay {
            let speed = best.isCode ? "\(Format.linesPerMinute(best.speed)) lines/min" : "\(Format.wpm(best.speed)) wpm net"
            lines.append(("Best day", "\(best.day), \(speed)"))
        }
        if let peak = report.peak {
            lines.append(("Peak hours", "\(Int((peak.uplift * 100).rounded()))% faster in sentences between \(Format.hour(peak.startHour)) and \(Format.hour(peak.endHour))"))
        } else {
            lines.append(("Peak hours", "not enough data yet, or no two-hour window stands out"))
        }
        if let pair = report.costliestPair {
            lines.append(("Costliest pair", "\(pair.bigram): \(pair.errors) slips in \(pair.count), \(Format.duration(pair.costSeconds)) lost"))
        } else {
            lines.append(("Costliest pair", "none with enough data"))
        }
        return lines
    }
}

extension Format {
    /// A signed change to a fixed number of decimals: `+3`, `-0.4`. Zero has no sign.
    public static func signed(_ value: Double, digits: Int = 0) -> String {
        let text = String(format: "%.\(digits)f", abs(value))
        if Double(text) == 0 { return text }
        return (value < 0 ? "-" : "+") + text
    }
}
