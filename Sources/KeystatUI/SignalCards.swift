import KeystatCore
import KeystatStore
import SwiftUI

/// Speed and accuracy per keyboard and keyboard layout. Drawn only when there is something to
/// compare: more than one keyboard-and-layout pair in the period.
struct KeyboardComparisonCard: View {
    let rows: [KeyboardStatRow]

    var body: some View {
        if rows.count > 1 {
            Card(title: "By keyboard and layout") {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    GridRow { Text("Keyboard"); Text("Layout"); Text("Active"); Text("Speed"); Text("Accuracy") }
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(rows, id: \.id) { row in
                        GridRow {
                            Text(row.keyboard)
                            Text(row.layoutName)
                            Text(Format.duration(row.totals.activeSeconds)).monospacedDigit()
                            Text("\(Format.wpm(row.totals.netWPM)) wpm").monospacedDigit()
                            Text(Format.percent(row.totals.accuracy)).monospacedDigit()
                        }
                    }
                }
                Text("Speed is correct words per active minute, over everything typed, code included, in all modes. With two keyboards attached, keys are told apart by keyboard type, so two keyboards of the same type count as one.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension KeyboardStatRow {
    var id: String { keyboard + "\u{1F}" + layout }
}

/// The shortcut coach: drawn only when the period has a long run of arrow keys or deletes in code.
struct CoachCard: View {
    let totals: Totals

    var body: some View {
        let lines = ShortcutCoach.lines(totals)
        if !lines.isEmpty {
            Card(title: "Shortcut coach") {
                ForEach(lines, id: \.self) { line in
                    Label(line, systemImage: "keyboard").fixedSize(horizontal: false, vertical: true)
                }
                Text("A long run is \(KeyRunCounter.minimumLength) or more presses in a row, each under a second after the one before, in coding and terminal apps.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// How much of the period's typing happened while the microphone was in use. Nothing when none did.
struct CallNoteLine: View {
    let totals: Totals

    var body: some View {
        if let note = CallNote.line(totals) {
            Label("\(note): the microphone was in use. It still counts under its mode.", systemImage: "phone")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// The fatigue nudge's switch, with whether its notification can arrive.
struct FatigueToggle: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        Toggle("Nudge me when my typing slows and corrections rise", isOn: Binding(
            get: { model.settings.fatigueNudges },
            set: { on in
                model.update { $0.fatigueNudges = on }
                // The agent asks macOS for permission to notify and reports the answer a moment later.
                for delay in [1.0, 4.0, 15.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak model] in model?.reloadAgent() }
                }
            }
        ))
        if model.settings.fatigueNudges {
            let status = model.agent?.breakReminderStatus
            Text("One notification per working session, when the last two of at least four ten-minute windows are 15% slower than the first two and have 1.5 points more backspaces. Notifications: \(status ?? "unknown; the agent has not reported yet").")
                .font(.caption).foregroundStyle(status == "on" ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The switch for the weekly report's notification, with whether it can arrive.
struct WeeklyReportToggle: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        Toggle("Send me this report as a notification each week", isOn: Binding(
            get: { model.settings.weeklyReportNotification },
            set: { on in
                model.update { $0.weeklyReportNotification = on }
                // The agent asks macOS for permission to notify and reports the answer a moment later.
                for delay in [1.0, 4.0, 15.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak model] in model?.reloadAgent() }
                }
            }
        ))
        if model.settings.weeklyReportNotification {
            let status = model.agent?.breakReminderStatus
            Text("Once a week, the first time Keystat is running on or after Monday 09:00. Clicking it opens this dashboard. Notifications: \(status ?? "unknown; the agent has not reported yet").")
                .font(.caption).foregroundStyle(status == "on" ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
