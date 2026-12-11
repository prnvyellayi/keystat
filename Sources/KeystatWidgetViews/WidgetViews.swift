import KeystatCore
import SwiftUI

/// The three sizes Keystat's widget comes in, with the space macOS gives each on the desktop.
public enum WidgetSize: String, CaseIterable, Sendable {
    case small, medium, large

    public var points: CGSize {
        switch self {
        case .small: return CGSize(width: 170, height: 170)
        case .medium: return CGSize(width: 364, height: 170)
        case .large: return CGSize(width: 364, height: 382)
        }
    }
}

/// One widget, drawn from a snapshot. It draws no background and no outer margin: WidgetKit
/// supplies both, and so does the developer tool when it renders these.
///
/// Pass the snapshot through `shown(on:)` first, so yesterday's file is not shown as today.
public struct KeystatWidgetView: View {
    let snapshot: WidgetSnapshot?
    let size: WidgetSize

    public init(snapshot: WidgetSnapshot?, size: WidgetSize) {
        self.snapshot = snapshot
        self.size = size
    }

    public var body: some View {
        if let snapshot {
            switch size {
            case .small: SmallWidget(snapshot: snapshot)
            case .medium: MediumWidget(snapshot: snapshot)
            case .large: LargeWidget(snapshot: snapshot)
            }
        } else {
            // No file yet, or one this build cannot read: say what to do, never show made-up numbers.
            VStack(spacing: 6) {
                Image(systemName: "keyboard").font(.system(size: 22)).foregroundStyle(.secondary)
                Text("Open Keystat to see your typing here.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Shared pieces

enum WidgetStyle {
    /// The same colours the dashboard and the menu-bar panel give each mode.
    static func color(_ modeID: String) -> Color {
        switch modeID {
        case "prose": return .blue
        case "coding": return .purple
        case "terminal": return .green
        case "prompting": return .indigo
        case "chat": return .orange
        case "browser": return .teal
        case "other": return .gray
        default: return .pink
        }
    }

    static func label(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 9, weight: .semibold)).kerning(0.4).foregroundStyle(.secondary).lineLimit(1)
    }

    static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension WidgetSnapshot {
    /// A day of nothing but code is scored in lines; anything else in words.
    var codeOnly: Bool { sentenceWPM == nil && codeLinesPerMinute != nil }
    var speedText: String { codeOnly ? Format.linesPerMinute(codeLinesPerMinute) : Format.wpm(sentenceWPM) }
    var speedUnit: String { codeOnly ? "lines/min" : "wpm" }
}

/// Today's goal as a ring, with the time typed in the middle. Green once the goal is met.
struct GoalRing: View {
    let fraction: Double
    let met: Bool
    let text: String

    var body: some View {
        ZStack {
            Circle().stroke(Color.gray.opacity(0.25), lineWidth: 6)
            Circle().trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(met ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(text).font(WidgetStyle.number(13)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 9)
        }
        .padding(3)
    }
}

// MARK: - Small: speed, accuracy and the goal ring

struct SmallWidget: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(snapshot.speedText).font(WidgetStyle.number(40, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(snapshot.speedUnit).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(snapshot.hasTypingToday ? (snapshot.codeOnly ? "code today" : "sentences today") : "nothing typed yet today")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 6)
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Format.percent(snapshot.accuracy)).font(WidgetStyle.number(19)).monospacedDigit().lineLimit(1)
                    Text("accuracy").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let goal = snapshot.goal {
                    GoalRing(fraction: goal.fraction, met: goal.isMet, text: Format.duration(snapshot.activeSeconds))
                        .frame(width: 62, height: 62)
                        .accessibilityLabel(goal.kind == .activeMinutes
                            ? "\(goal.progress) of \(goal.target) minutes typed"
                            : "\(goal.progress) of \(goal.target) words, \(Format.duration(snapshot.activeSeconds)) typed")
                } else {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Format.duration(snapshot.activeSeconds)).font(WidgetStyle.number(19)).monospacedDigit().lineLimit(1)
                        Text("typing").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Medium: typing by hour, and where it went

struct MediumWidget: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Today").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if snapshot.hasTypingToday {
                    Text("\(Format.duration(snapshot.activeSeconds)) typing · \(snapshot.speedText) \(snapshot.speedUnit)")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if snapshot.hasTypingToday {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        WidgetStyle.label("Minutes by hour")
                        HourBars(minutes: snapshot.minutesByHour)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        WidgetStyle.label("By mode")
                        ModeList(modes: snapshot.modes)
                        Spacer(minLength: 0)
                    }
                    .frame(width: 128)
                }
            } else {
                Text("Nothing typed yet today. Your hours and modes appear here as you type.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A bar per hour of today. Shows the working day, widened to wherever there is typing.
struct HourBars: View {
    let minutes: [Double]

    var body: some View {
        let typed = minutes.indices.filter { minutes[$0] > 0 }
        let first = min(typed.first ?? 9, 9)
        let last = max(typed.last ?? 18, 18)
        let hours = Array(first...last)
        let peak = max(minutes.max() ?? 0, 1)
        VStack(spacing: 3) {
            GeometryReader { geometry in
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(hours, id: \.self) { hour in
                        let value = minutes[hour]
                        RoundedRectangle(cornerRadius: 2)
                            .fill(value > 0 ? Color.accentColor : Color.gray.opacity(0.22))
                            // An hour with nothing typed keeps a stub, so the gap reads as an hour.
                            .frame(height: value > 0 ? max(3, geometry.size.height * value / peak) : 2)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            HStack(spacing: 2) {
                ForEach(hours, id: \.self) { hour in
                    // Every third hour is named; the rest would not fit.
                    Text((hour - first) % 3 == 0 ? String(format: "%02d", hour) : "")
                        .font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize().frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 10)
                }
            }
        }
        .accessibilityLabel("Minutes typed in each hour of today, peaking at \(Int(peak.rounded())) minutes")
    }
}

/// Today's four longest modes, each with its colour and time.
struct ModeList: View {
    let modes: [WidgetSnapshot.ModeShare]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(modes.prefix(4)) { mode in
                HStack(spacing: 5) {
                    Circle().fill(WidgetStyle.color(mode.id)).frame(width: 7, height: 7)
                    Text(mode.name).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 2)
                    Text(Format.duration(mode.activeSeconds)).font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
        }
    }
}

// MARK: - Large: when you type, and the keys that slip

struct LargeWidget: View {
    let snapshot: WidgetSnapshot

    static let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let weekdayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("When you type").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Text("last 4 weeks").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if snapshot.hasPatterns {
                HourGrid(grid: snapshot.grid).padding(.top, 8)
                if let busiest = Self.busiest(snapshot.grid) {
                    Text("Most typing: \(busiest)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 5)
                }
            } else {
                Text("Nothing recorded in the last 4 weeks. The hours you type in fill this grid.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.top, 8)
            }
            Spacer(minLength: 8)
            Text("Keys that slip most").font(.system(size: 13, weight: .semibold))
            if snapshot.errorKeys.isEmpty {
                Text("Not enough typing yet to rank keys.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 6).frame(height: 46, alignment: .top)
            } else {
                HStack(spacing: 8) {
                    ForEach(snapshot.errorKeys, id: \.label) { key in
                        ErrorKeyTile(key: key).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// `Thursdays, 10:00–11:00`: the weekday and hour with the most typing.
    static func busiest(_ grid: [[Double]]) -> String? {
        var best: (row: Int, hour: Int, minutes: Double)?
        for (row, hours) in grid.enumerated() {
            for (hour, minutes) in hours.enumerated() where minutes > (best?.minutes ?? 0) {
                best = (row, hour, minutes)
            }
        }
        guard let best, weekdays.indices.contains(best.row) else { return nil }
        return "\(weekdayNames[best.row])s, \(Format.hour(best.hour))–\(Format.hour((best.hour + 1) % 24))"
    }
}

/// Seven rows of 24 hours. The more typing in a cell over the four weeks, the stronger its colour.
struct HourGrid: View {
    let grid: [[Double]]

    private static let labelWidth: CGFloat = 26
    private static let gap: CGFloat = 2

    var body: some View {
        let peak = max(grid.joined().max() ?? 0, 1)
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(Array(grid.enumerated()), id: \.offset) { row, hours in
                HStack(spacing: Self.gap) {
                    Text(LargeWidget.weekdays.indices.contains(row) ? LargeWidget.weekdays[row] : "")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(width: Self.labelWidth, alignment: .leading)
                    ForEach(Array(hours.enumerated()), id: \.offset) { _, minutes in
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Self.fill(minutes / peak))
                            .frame(maxWidth: .infinity)
                    }
                }
                // Rows share whatever height the widget has left, so the grid fills the space above the keys.
                .frame(minHeight: 14, maxHeight: 30)
            }
            HStack(spacing: Self.gap) {
                Color.clear.frame(width: Self.labelWidth, height: 1)
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? String(format: "%02d", hour) : "")
                        .font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 10)
                }
            }
        }
        .accessibilityLabel("Typing by weekday and hour over the last four weeks")
    }

    /// Empty cells stay faintly visible so the grid reads as a grid. The square root lifts the
    /// quieter hours, which a straight scale would leave almost blank beside one busy hour.
    static func fill(_ share: Double) -> Color {
        share > 0 ? Color.accentColor.opacity(0.22 + 0.78 * min(1, share).squareRoot()) : Color.gray.opacity(0.16)
    }
}

/// A key drawn as a keycap, with how often it needed correcting.
struct ErrorKeyTile: View {
    let key: WidgetSnapshot.ErrorKey

    var body: some View {
        HStack(spacing: 7) {
            Text(key.label)
                .font(.system(size: key.label.count > 1 ? 10 : 17, weight: .semibold, design: key.label.count > 1 ? .default : .monospaced))
                .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.gray.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.gray.opacity(0.4), lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.percent(key.errorRate)).font(WidgetStyle.number(15)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Text("\(key.errors) of \(key.presses)").font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(key.label): corrected \(key.errors) of \(key.presses) times")
    }
}
