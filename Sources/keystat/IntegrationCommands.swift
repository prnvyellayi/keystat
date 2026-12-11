import Foundation
import KeystatCore
import KeystatStore

/// `keystat export activitywatch`: hourly aggregates as a file ActivityWatch can import.
func exportActivityWatchCommand() throws {
    arguments.removeFirst()   // "activitywatch"
    let days = try option("--days").map { text -> Int in
        guard let value = Int(text), value > 0 else { throw CLIError(message: "--days needs a positive number.", code: 2) }
        return value
    } ?? 3650
    let out = option("--out") ?? "keystat-activitywatch.json"
    guard arguments.isEmpty else {
        throw CLIError(message: "Usage: keystat export activitywatch [--days N] [--out <path>]", code: 2)
    }
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    let rows = try store.hourlyRows(in: range)
    let url = URL(fileURLWithPath: out)
    try ActivityWatchExport.json(rows: rows, created: Date()).write(to: url, options: .atomic)
    if json {
        try emit(["path": url.path, "bucket": ActivityWatchExport.bucketID, "events": rows.count, "from": range.from, "to": range.to] as [String: Any])
    } else {
        print("Wrote \(url.path): \(rows.count) events in bucket \(ActivityWatchExport.bucketID), \(range.from) to \(range.to).")
        print("Import it in ActivityWatch with: curl -X POST -H 'Content-Type: application/json' --data-binary @\(url.lastPathComponent) http://localhost:5600/api/0/import")
    }
}
