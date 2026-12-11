import Foundation

/// When the weekly report's notification is due, and what it says.
public enum WeeklyReportNotice {
    public static let title = "Your typing last week"
    /// The notification is due from this hour on Monday, local time.
    public static let hour = 9

    /// The week to notify for now, or nil when none is due.
    ///
    /// A week runs Monday to Sunday and is named by its Monday (`yyyy-MM-dd`). The notification
    /// for a week reports on the week before it. It is due from Monday 09:00 local time until the
    /// week ends, once: `lastNotifiedWeek` is the week last notified for. A week named later than
    /// the current one (the clock was set back) also counts as notified.
    public static func weekDue(now: Date, lastNotifiedWeek: String?, calendar: Calendar = .current) -> String? {
        let today = calendar.startOfDay(for: now)
        // Weekday 1 is Sunday, so Monday is 2.
        let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -sinceMonday, to: today) else { return nil }
        let due = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: monday) ?? monday.addingTimeInterval(Double(hour) * 3600)
        guard now >= due else { return nil }
        let week = DayClock(calendar: calendar).day(monday)
        if let lastNotifiedWeek, lastNotifiedWeek >= week { return nil }
        return week
    }

    /// The notification's text: active time, speed in sentences with its change, and the report's
    /// tip if it has one. Nil when nothing was typed in the week, which is not worth a notification.
    public static func body(_ report: WeeklyReport) -> String? {
        guard report.hasData else { return nil }
        var parts = ["Active typing \(Format.duration(report.activeSeconds.value ?? 0))."]
        if let sentences = ReportText.lines(report).first(where: { $0.label == "Sentences" }) {
            parts.append("Sentences \(sentences.value).")
        }
        if let tip = report.tip { parts.append(tip.text) }
        return parts.joined(separator: " ")
    }
}
