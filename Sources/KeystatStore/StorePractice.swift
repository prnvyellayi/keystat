import Foundation
import KeystatCore

/// Practice drills: what is stored about them, and how the practised pairs fare in real work.
extension Store {
    /// Adds a finished drill's counts to what is stored for that day and pair. A pair that is not
    /// two plain letters is refused, so the column can never hold anything longer.
    public func addPractice(day: String, pair: String, _ stat: PracticeStat) throws {
        guard DrillBuilder.isDrillable(pair) else {
            throw DatabaseError(message: "not a letter pair", code: -1)
        }
        try db.run("""
        INSERT INTO practice(day, pair, drills, chars, errors, seconds) VALUES(?,?,?,?,?,?)
        ON CONFLICT(day, pair) DO UPDATE SET
            drills = drills + excluded.drills, chars = chars + excluded.chars,
            errors = errors + excluded.errors, seconds = seconds + excluded.seconds
        """, [.text(day), .text(pair), .int(stat.drills), .int(stat.chars), .int(stat.errors), .double(stat.seconds)])
    }

    /// Every practised pair with the day it was first practised and its practice totals, by pair.
    public func practisedPairs() throws -> [(pair: String, firstDay: String, stat: PracticeStat)] {
        try db.query("""
        SELECT pair, MIN(day), SUM(drills), SUM(chars), SUM(errors), SUM(seconds) FROM practice
        GROUP BY pair ORDER BY pair
        """) {
            (pair: $0.text(0), firstDay: $0.text(1),
             stat: PracticeStat(drills: $0.int(2), chars: $0.int(3), errors: $0.int(4), seconds: $0.double(5)))
        }
    }

    /// Practice totals over a range of days.
    public func practiceTotals(in range: DayRange) throws -> PracticeStat {
        try db.query("""
        SELECT SUM(drills), SUM(chars), SUM(errors), SUM(seconds) FROM practice WHERE day BETWEEN ? AND ?
        """, [.text(range.from), .text(range.to)]) {
            PracticeStat(drills: $0.int(0), chars: $0.int(1), errors: $0.int(2), seconds: $0.double(3))
        }.first ?? PracticeStat()
    }

    /// One pair's real-work counts over a range of days.
    public func bigramStat(_ pair: String, in range: DayRange) throws -> BigramStat {
        try db.query("""
        SELECT SUM(count), SUM(errors), SUM(cost_s), SUM(interval_s) FROM bigram_stats
        WHERE bigram = ? AND day BETWEEN ? AND ?
        """, [.text(pair), .text(range.from), .text(range.to)]) {
            BigramStat(count: $0.int(0), errors: $0.int(1), costSeconds: $0.double(2), intervalSeconds: $0.double(3))
        }.first ?? BigramStat()
    }

    /// The pairs to practise now: the costliest of the last 7 days, as the "Costliest pairs" table ranks them.
    public func pairsToPractise(now: Date = Date(), calendar: Calendar = .current) throws -> [(bigram: String, stat: BigramStat)] {
        DrillBuilder.pairs(from: try bigrams(in: .last(7, now: now, calendar: calendar)).map { (bigram: $0.bigram, stat: $0.stat) })
    }

    /// For each practised pair, real work before the first practice against real work since.
    /// Practice is typed in Keystat's own window, which capture excludes, so the real-work
    /// figures hold none of it.
    public func practiceTransfer(now: Date = Date(), calendar: Calendar = .current) throws -> [PracticeTransfer] {
        let today = DayClock(calendar: calendar).day(now)
        return try practisedPairs().compactMap { entry in
            guard let windows = PracticeTransfer.windows(firstDay: entry.firstDay, today: today, calendar: calendar) else { return nil }
            return PracticeTransfer(
                pair: entry.pair, firstPracticeDay: entry.firstDay, practice: entry.stat,
                before: try bigramStat(entry.pair, in: windows.before),
                since: try windows.since.map { try bigramStat(entry.pair, in: $0) } ?? BigramStat()
            )
        }
    }
}
