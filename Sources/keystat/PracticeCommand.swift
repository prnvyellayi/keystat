import Foundation
import KeystatCore
import KeystatStore

/// `keystat practice`: the pairs to practise and whether practice shows in real work. The drills
/// themselves are typed in the dashboard, whose window capture leaves out; a terminal is captured.
func practiceCommand() throws {
    let store = try openStore(mustExist: true)
    let pairs = try store.pairsToPractise()
    let transfer = try store.practiceTransfer()
    let today = try store.practiceTotals(in: .today())
    if json {
        func stat(_ s: BigramStat) -> [String: Any] {
            ["uses": s.count, "errors": s.errors, "error_rate": round(s.errorRate, 4)]
        }
        func reading(_ r: PracticeTransfer.Reading) -> String {
            switch r {
            case .notEnoughUses: return "not_enough_uses"
            case .lower: return "lower"
            case .higher: return "higher"
            case .same: return "same"
            }
        }
        try emit([
            "pairs": pairs.map {
                ["pair": $0.bigram, "uses": $0.stat.count, "errors": $0.stat.errors, "cost_seconds": round($0.stat.costSeconds)] as [String: Any]
            },
            "today": ["drills": today.drills, "chars": today.chars, "errors": today.errors, "seconds": round(today.seconds)] as [String: Any],
            "carry_over": transfer.map {
                ["pair": $0.pair, "first_practice_day": $0.firstPracticeDay, "drills": $0.practice.drills,
                 "before": stat($0.before), "since": stat($0.since), "reading": reading($0.reading)] as [String: Any]
            },
            "minimum_uses_to_compare": PracticeTransfer.minimumUses,
            "caveat": PracticeTransfer.caveat,
        ] as [String: Any])
        return
    }
    print("Pairs to practise (costliest of the last 7 days)")
    if pairs.isEmpty {
        print("  None: no letter pair has at least \(DrillBuilder.minimumPairCount) uses and one error in the last 7 days.")
    }
    for row in pairs {
        print("  \(row.bigram)  \(row.stat.errors) errors in \(row.stat.count) (\(Format.percent(row.stat.errorRate))), \(Format.duration(row.stat.costSeconds)) lost")
    }
    print("  Drills are typed in the dashboard (`keystat open`, Practice), where typing is never captured.")
    if today.drills > 0 {
        print("  Today: \(today.drills) \(today.drills == 1 ? "line" : "lines"), \(Format.wpm(today.wpm)) wpm, \(Format.percent(today.accuracy, digits: 0)) accurate.")
    }

    print("\nIs it carrying over? (error rate in real work)")
    if transfer.isEmpty {
        print("  Nothing practised yet.")
    } else {
        func rate(_ s: BigramStat) -> String { s.count > 0 ? "\(Format.percent(s.errorRate)) of \(s.count)" : "no uses" }
        print("  \(pad("Pair", 5)) \(pad("First practised", 16)) \(pad("Lines", 6)) \(pad("\(PracticeTransfer.daysBefore) days before", 16)) \(pad("Days since", 16)) Reading")
        for row in transfer {
            print("  \(pad(row.pair, 5)) \(pad(row.firstPracticeDay, 16)) \(pad(String(row.practice.drills), 6)) \(pad(rate(row.before), 16)) \(pad(rate(row.since), 16)) \(row.readingText)")
        }
    }
    print("  \(PracticeTransfer.caveat)")
}
