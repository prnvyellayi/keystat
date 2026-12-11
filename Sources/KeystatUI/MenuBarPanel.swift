import Charts
import KeystatCore
import SwiftUI

/// What the menu-bar panel shows. The agent fills it in; the view only draws it.
public struct PanelSnapshot {
    public enum Status: Equatable {
        case notSetUp
        case needsPermission
        case paused(until: Date?)
        case blind(holder: String)
        case excluded(app: String)
        case capturing(mode: Mode, app: String?)
        case off
    }

    public var status: Status = .off
    public var today = Totals.zero
    public var byMode: [(mode: Mode, totals: Totals)] = []
    public var byHour: [Int: Totals] = [:]
    /// The burst being typed, once it has run long enough for its speed to mean something.
    public var live: LiveBurst?
    public var blindSeconds: Double = 0
    /// The daily goal with today's progress and the streak. Nil when no goal is set.
    public var goal: GoalStatus?
    /// Warnings worth a line: a composing input method, the last error.
    public var notes: [String] = []

    public init() {}
}

public final class PanelModel: ObservableObject {
    @Published public var snapshot = PanelSnapshot()
    public init() {}
}

public struct PanelActions {
    public var pause: () -> Void = {}
    public var pauseForAnHour: () -> Void = {}
    public var resume: () -> Void = {}
    public var setUp: () -> Void = {}
    public var openDashboard: () -> Void = {}
    public var openStore: () -> Void = {}
    public var quit: () -> Void = {}

    public init() {}
}

/// The widget that drops down from the menu-bar item: today at a glance, with no window to manage.
public struct MenuBarPanelView: View {
    @ObservedObject var model: PanelModel
    let actions: PanelActions

    public static let width: CGFloat = 320

    public init(model: PanelModel, actions: PanelActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        let s = model.snapshot
        VStack(alignment: .leading, spacing: 14) {
            statusRow(s.status)

            if let prompt = Self.setupPrompt(s.status) {
                // Nothing can be measured yet, so say what to do instead of showing empty numbers.
                Text(prompt).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action: actions.setUp) {
                    Text("Set up Keystat").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            if !s.today.isEmpty {
            HStack(alignment: .center, spacing: 16) {
                hero(s)
                Divider().frame(height: 54)
                VStack(alignment: .leading, spacing: 8) {
                    sideStat(Format.percent(s.today.accuracy), label: "accuracy", symbol: "scope")
                        .help("Share of typed characters you did not delete.")
                    sideStat(Format.duration(s.today.activeSeconds), label: "typing time", symbol: "clock")
                        .help("Time actually spent typing today. Pauses longer than a few seconds are left out.")
                }
            }

            }

            if s.today.isEmpty {
                if Self.setupPrompt(s.status) == nil {
                Text(Self.emptyMessage(s.status))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("Typing by hour")
                    hourChart(s.byHour)
                }
                // A mode with time at the keyboard but nothing typed is left out.
                let typedModes = s.byMode.filter { $0.totals.hasTyping }
                if !typedModes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        sectionLabel("Where you typed")
                        modeRows(typedModes)
                    }
                }
            }

            if let goal = s.goal, Self.setupPrompt(s.status) == nil {
                goalLine(goal)
            }

            if s.blindSeconds > 0 {
                Label("\(Format.duration(s.blindSeconds)) today could not be measured: a password field or secure input hid your keys.", systemImage: "eye.slash")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(s.notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            controls(s.status)
        }
        .padding(16)
        .frame(width: Self.width)
    }

    /// What to tell someone who has not finished setting up, or nil once capture can run.
    static func setupPrompt(_ status: PanelSnapshot.Status) -> String? {
        switch status {
        case .notSetUp:
            return "Keystat measures how you type, never what you type. It starts once you have read and accepted its privacy rules."
        case .needsPermission:
            return "macOS needs your permission before Keystat can measure typing. Turn on Keystat under System Settings → Privacy & Security → Input Monitoring."
        default:
            return nil
        }
    }

    /// What to say when there are no numbers for today yet.
    static func emptyMessage(_ status: PanelSnapshot.Status) -> String {
        switch status {
        case .paused: return "Nothing typed yet today, and capture is paused. Nothing is measured until you resume."
        case .excluded: return "Nothing typed yet today. This app is excluded; typing in other apps will show up here."
        case .blind: return "Nothing measured yet today. A password field or secure input is hiding your keys right now."
        default: return "Nothing typed yet today. Start typing in any app and your speed appears here."
        }
    }

    /// The one number to read at a glance: speed right now while typing, today's speed otherwise.
    private func hero(_ s: PanelSnapshot) -> some View {
        let split = s.byMode.splitByRule()
        // Sentences are scored in words. A day of nothing but code is scored in lines instead.
        let codeOnly = s.live == nil && split.sentences.isEmpty && !split.code.isEmpty
        let isLive = s.live != nil
        let value = codeOnly ? Format.linesPerMinute(split.code.linesPerMinute) : Format.wpm(s.live?.netWPM ?? split.sentences.netWPM)
        let caption = isLive ? "right now" : (codeOnly ? "today, lines of code" : "today, in sentences")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 46, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(codeOnly ? "lines/min" : "wpm").font(.title3.weight(.medium)).foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                if isLive {
                    Circle().fill(.green).frame(width: 6, height: 6)
                }
                Text(caption).font(.caption).foregroundStyle(isLive ? .primary : .secondary)
            }
        }
        .help(codeOnly
            ? "Return presses per minute of typing in code."
            : "Correct words per minute of typing. A word you got wrong and then fixed counts as correct; punctuation and spaces are not counted. Code is scored in lines, below.")
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sideStat(_ value: String, label: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.callout).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(label).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// One compact line for the daily goal, over a thin bar of today's progress.
    private func goalLine(_ goal: GoalStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: goal.isMet ? "checkmark.circle.fill" : "target")
                    .foregroundStyle(goal.isMet ? Color.green : Color.secondary)
                Text(goal.line).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .font(.caption)
            GoalBar(fraction: goal.fraction, met: goal.isMet).frame(height: 3)
        }
        .help(goal.goal.kind == .activeMinutes
            ? "Minutes of active typing today against your daily goal. The streak counts days in a row the goal was met."
            : "Correct words in sentences today against your daily goal; code does not count. The streak counts days in a row the goal was met.")
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(0.5).foregroundStyle(.tertiary)
    }

    // MARK: - Pieces

    private func statusRow(_ status: PanelSnapshot.Status) -> some View {
        let (color, text) = Self.describe(status)
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.subheadline.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    static func describe(_ status: PanelSnapshot.Status) -> (Color, String) {
        switch status {
        case .notSetUp: return (.gray, "Not set up: nothing is measured")
        case .needsPermission: return (.orange, "Waiting for Input Monitoring permission")
        case .paused(let until):
            return (.gray, until.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused")
        case .blind(let holder): return (.gray, "Blind: \(holder) is holding secure input")
        case .excluded(let app): return (.red, "\(app) is excluded: nothing is recorded")
        case .capturing(let mode, let app): return (ModeStyle.color(mode.id), mode.name + (app.map { " · \($0)" } ?? ""))
        case .off: return (.gray, "Not capturing")
        }
    }

    private func hourChart(_ byHour: [Int: Totals]) -> some View {
        // Show the working day, widened to wherever there is data.
        let hours = byHour.filter { $0.value.activeSeconds >= 1 }.keys
        let first = min(hours.min() ?? 9, 9)
        let last = max(hours.max() ?? 18, 18)
        return Chart(first...last, id: \.self) { hour in
            BarMark(x: .value("Hour", hour), y: .value("Minutes", (byHour[hour]?.activeSeconds ?? 0) / 60), width: .fixed(13))
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(3)
        }
        .chartXScale(domain: (Double(first) - 0.6)...(Double(last) + 0.6))
        .chartXAxis {
            // The last hour is left unlabelled: its label would run off the edge.
            AxisMarks(values: Array(stride(from: first, to: last, by: 3))) { value in
                AxisValueLabel { Text(String(format: "%02d", value.as(Int.self) ?? 0)) }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { _ in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel()
            }
        }
        .frame(height: 70)
    }

    private func modeRows(_ rows: [(mode: Mode, totals: Totals)]) -> some View {
        let longest = max(rows.map(\.totals.activeSeconds).max() ?? 1, 1)
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(rows.prefix(4), id: \.mode.id) { row in
                GridRow {
                    Text(row.mode.name)
                    GeometryReader { geometry in
                        Capsule()
                            .fill(ModeStyle.color(row.mode.id).opacity(0.8))
                            .frame(width: max(4, geometry.size.width * row.totals.activeSeconds / longest))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 6)
                    Text(Format.duration(row.totals.activeSeconds)).foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(Format.speed(row.totals, rule: row.mode.wordRule)).gridColumnAlignment(.trailing)
                }
            }
        }
        .font(.callout)
        .monospacedDigit()
    }

    @ViewBuilder private func controls(_ status: PanelSnapshot.Status) -> some View {
        HStack(spacing: 8) {
            switch status {
            case .notSetUp, .needsPermission:
                EmptyView()
            case .paused:
                Button("Resume", action: actions.resume)
            default:
                Button("Pause", action: actions.pause)
                Button("1 hour", action: actions.pauseForAnHour)
            }
            Spacer(minLength: 0)
            Button("Dashboard", action: actions.openDashboard)
            Menu {
                Button("What We Store…", action: actions.openStore)
                Divider()
                Button("Quit Keystat", action: actions.quit)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .controlSize(.small)
    }
}

/// A thin progress bar for the daily goal: green once the goal is met.
struct GoalBar: View {
    let fraction: Double
    let met: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.25))
                Capsule().fill(met ? Color.green : Color.accentColor)
                    .frame(width: max(0, geometry.size.width * min(1, max(0, fraction))))
            }
        }
    }
}
