import Foundation
import KeystatCore

extension Store {
    /// What the desktop widgets show, read from what is stored now.
    public func widgetSnapshot(settings: UserSettings, now: Date = Date(), calendar: Calendar = .current) throws -> WidgetSnapshot {
        let today = DayRange.today(now: now, calendar: calendar)
        let recent = DayRange.last(WidgetSnapshot.patternDays, now: now, calendar: calendar)
        let rules = settings.rules
        let byMode = try totalsByMode(in: today).map { entry in
            // A mode that no longer exists is scored as sentences, as it is everywhere else.
            (mode: rules.mode(id: entry.key) ?? Mode(id: entry.key, name: entry.key.capitalized, wordRule: .dictionary), totals: entry.value)
        }
        var hours: [String: WidgetSnapshot.HourCell] = [:]
        for row in try hourlyRows(in: recent) {
            let key = "\(row.key.day) \(row.key.hour)"
            hours[key, default: WidgetSnapshot.HourCell(day: row.key.day, hour: row.key.hour, activeSeconds: 0)]
                .activeSeconds += row.totals.activeSeconds
        }
        return WidgetSnapshot.build(
            now: now, calendar: calendar,
            todayByMode: byMode, todayByHour: try totalsByHour(in: today),
            goal: try goalStatus(settings: settings, now: now, calendar: calendar),
            recentHours: Array(hours.values),
            recentKeys: try keyStats(in: recent).map { (char: $0.char, stat: $0.stat) }
        )
    }
}

/// The snapshot file on disk. The agent is its only writer.
public enum WidgetSnapshotFile {
    /// Beside the database, so a scratch database (`KEYSTAT_DB`) gets a scratch snapshot and the
    /// real one is never overwritten with made-up numbers.
    public static var defaultURL: URL {
        Store.defaultURL.deletingLastPathComponent().appendingPathComponent(WidgetSnapshot.fileName)
    }

    /// Replaces the file in one step, so a reader never sees half of it. Readable by the owner only.
    public static func write(_ snapshot: WidgetSnapshot, to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try snapshot.encoded().write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Nil when the file is missing or is not a snapshot this build understands.
    public static func read(from url: URL = defaultURL) -> WidgetSnapshot? {
        (try? Data(contentsOf: url)).flatMap(WidgetSnapshot.decode)
    }
}
