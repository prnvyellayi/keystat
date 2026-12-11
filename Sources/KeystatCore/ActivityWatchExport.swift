import Foundation

/// Hourly aggregates in ActivityWatch's bucket export format, the JSON its server writes at
/// `/api/0/export` and reads at `/api/0/import`:
///
///     {"buckets": {"<id>": {"id", "type", "client", "hostname", "created", "data", "events": [
///         {"timestamp": <RFC 3339>, "duration": <seconds>, "data": {...}}]}}}
///
/// One event per stored hour and mode. The format requires a hostname; this writes "unknown",
/// never the Mac's name.
public enum ActivityWatchExport {
    public static let bucketID = "keystat-typing"
    public static let bucketType = "app.keystat.typing"
    public static let client = "keystat"
    public static let hostname = "unknown"

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private static func rounded(_ value: Double?, _ places: Int) -> Any {
        guard let value, value.isFinite else { return NSNull() }
        let factor = pow(10, Double(places))
        return (value * factor).rounded() / factor
    }

    /// The export as a JSON object. `rows` are stored hours; a row whose day cannot be read is left out.
    /// An event starts at the top of its hour in `calendar`'s time zone and lasts the hour's active seconds.
    public static func object(rows: [(key: HourKey, totals: Totals)], created: Date, calendar: Calendar = .current) -> [String: Any] {
        let clock = DayClock(calendar: calendar)
        let events: [[String: Any]] = rows.compactMap { row in
            guard (0...23).contains(row.key.hour), let day = clock.date(fromDay: row.key.day),
                  let start = calendar.date(byAdding: .hour, value: row.key.hour, to: day) else { return nil }
            return [
                "timestamp": timestamp(start),
                "duration": rounded(min(max(row.totals.activeSeconds, 0), 3600), 3),
                "data": [
                    "mode": row.key.modeID,
                    "net_wpm": rounded(row.totals.netWPM, 1),
                    "chars": row.totals.chars,
                    "accuracy": rounded(row.totals.accuracy, 4),
                ] as [String: Any],
            ]
        }
        let bucket: [String: Any] = [
            "id": bucketID, "type": bucketType, "client": client, "hostname": hostname,
            "created": timestamp(created), "data": [String: Any](), "events": events,
        ]
        return ["buckets": [bucketID: bucket]]
    }

    public static func json(rows: [(key: HourKey, totals: Totals)], created: Date, calendar: Calendar = .current) throws -> Data {
        try JSONSerialization.data(withJSONObject: object(rows: rows, created: created, calendar: calendar), options: [.prettyPrinted, .sortedKeys])
    }
}
