import AppKit
import Charts
import KeystatCore
import KeystatStore
import SwiftUI

public enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case keyboard = "Keyboard"
    case bigrams = "Letter pairs"
    case practice = "Practice"
    case apps = "Apps & modes"
    case boards = "Boards"
    case store = "What we store"

    public var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .keyboard: return "keyboard"
        case .bigrams: return "character.textbox"
        case .practice: return "figure.strengthtraining.traditional"
        case .apps: return "square.stack.3d.up"
        case .boards: return "trophy"
        case .store: return "lock.shield"
        }
    }
}

public struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @State private var section: DashboardSection
    @StateObject private var practice: PracticeSession

    /// `practice` lets a caller hand in a practice sitting of its own; by default one is made.
    public init(model: DashboardModel, section: DashboardSection = .overview, practice: PracticeSession? = nil) {
        self.model = model
        _section = State(initialValue: section)
        _practice = StateObject(wrappedValue: practice ?? PracticeSession(store: model.store))
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red)
                }
                ScrollView {
                    content
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 600)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(DashboardSection.allCases) { item in
                Button {
                    section = item
                } label: {
                    Label(item.rawValue, systemImage: item.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 10)
                        .background(section == item ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            CaptureStatusBadge(agent: model.agent)
        }
        .padding(12)
        .frame(width: 190)
        .background(.quaternary.opacity(0.35))
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .overview: OverviewView(model: model)
        case .keyboard: KeyboardView(model: model)
        case .bigrams: BigramsView(model: model)
        case .practice: PracticeView(model: model, session: practice)
        case .apps: AppsView(model: model)
        case .boards: BoardsView(databaseURL: model.store.url)
        case .store: StoreView(model: model)
        }
    }
}

/// Says in one line whether capture is running, and why not if it isn't.
struct CaptureStatusBadge: View {
    let agent: AgentState?

    private var status: (text: String, color: Color) {
        guard let agent else { return ("Agent has not run yet", .gray) }
        if kill(agent.pid, 0) != 0 { return ("Agent is not running", .gray) }
        if !agent.permissionGranted { return ("Waiting for permission", .orange) }
        if agent.paused { return ("Paused", .orange) }
        if agent.lastError != nil { return ("Error: see keystat status", .red) }
        return ("Capturing", .green)
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: 8, height: 8)
            Text(status.text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Shared pieces

struct SectionHeader: View {
    let title: String
    @ObservedObject var model: DashboardModel
    var showsModeFilter = true

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.weight(.semibold))
            Spacer()
            if showsModeFilter {
                Picker("Mode", selection: $model.modeFilter) {
                    Text("All modes").tag(String?.none)
                    ForEach(model.settings.rules.allModes) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            Picker("Period", selection: $model.period) {
                ForEach(DashboardModel.Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var unit: String = ""
    var note: String = ""
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: prominent ? 40 : 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(unit).font(.callout).foregroundStyle(.secondary)
            }
            if !note.isEmpty {
                Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
            }
        }
        .padding(14)
        // Fills the row's height, so tiles whose notes wrap do not stand taller than their neighbours.
        .frame(maxWidth: .infinity, minHeight: prominent ? 104 : 84, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
    }
}

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject var model: DashboardModel

    private var rhythmLabel: String {
        guard let cv = model.totals.rhythmCV else { return "–" }
        return String(format: "%.2f", cv)
    }

    /// The line shown when capture was blind in the period, or nil when it never was.
    private var blindNote: String? {
        guard model.blindSeconds > 0, let top = model.blindByHolder.first else { return nil }
        let name: String
        if top.holder == "unknown" {
            name = "An app Keystat could not identify"
        } else {
            name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: top.holder)?
                .deletingPathExtension().lastPathComponent ?? top.holder
        }
        let share = model.blindByHolder.count > 1 ? " (\(Format.duration(top.seconds)))" : ""
        return "Capture was blind for \(Format.duration(model.blindSeconds)) in this period: another app's secure input hid your keys. \(name) held it longest\(share)."
    }

    var body: some View {
        let t = model.totals
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Overview", model: model)

            GoalCard(model: model)

            if let blindNote, t.isEmpty {
                Label(blindNote, systemImage: "eye.slash").font(.callout).foregroundStyle(.secondary)
            }
            if t.isEmpty {
                EmptyNote(text: "No typing recorded for this period.")
            } else {
                // Sentences are scored in words and code in lines; a mode filter picks one of them.
                let filtered = model.filteredRule
                let split = model.byMode.splitByRule()
                HStack(spacing: 12) {
                    if filtered != .token {
                        StatTile(label: "Speed in sentences", value: Format.wpm((filtered == nil ? split.sentences : t).netWPM), unit: "wpm",
                                 note: "Correct words per active minute; a word you fixed counts", prominent: true)
                    }
                    if filtered == .token || (filtered == nil && !split.code.isEmpty) {
                        StatTile(label: "Speed in code", value: Format.linesPerMinute((filtered == nil ? split.code : t).linesPerMinute), unit: "lines/min",
                                 note: "Return presses per active minute", prominent: true)
                    }
                    StatTile(label: "Accuracy", value: Format.percent(t.accuracy),
                             note: "\(t.deleted) of \(t.chars) characters deleted", prominent: true)
                    StatTile(label: "Active typing", value: Format.duration(t.activeSeconds),
                             note: "Pauses over \(String(format: "%g", model.settings.gapThreshold)) s are left out", prominent: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    StatTile(label: "Gross speed", value: Format.wpm(t.grossWPM), unit: "wpm",
                             note: "All keystrokes ÷ 5, code included")
                    // Bursts of code have no meaningful words per minute.
                    if filtered != .token {
                        StatTile(label: "Median burst in sentences", value: Format.wpm(model.medianBurstWPM), unit: "wpm",
                                 note: "Net speed of a typical burst of sentences")
                    }
                    StatTile(label: "Correction cost", value: t.correctionSecondsPerHour.map { Format.duration($0) } ?? "–",
                             unit: "per hour", note: "Backspacing and retyping")
                    StatTile(label: "Rhythm spread", value: rhythmLabel,
                             note: "Lower is steadier")
                    StatTile(label: "Working session", value: t.sessionSeconds > 0 ? Format.duration(t.sessionSeconds) : "–",
                             note: "Keyboard use with no gap over 5 minutes")
                }
                .fixedSize(horizontal: false, vertical: true)
                if let blindNote {
                    Label(blindNote, systemImage: "eye.slash").font(.callout).foregroundStyle(.secondary)
                }
                CallNoteLine(totals: t)

                CoachCard(totals: t)

                Card(title: "Peak hours for sentences") {
                    if let peak = model.peak {
                        Text("You type sentences \(Int((peak.uplift * 100).rounded()))% faster between \(Format.hour(peak.startHour)) and \(Format.hour(peak.endHour)) (\(Format.wpm(peak.netWPM)) wpm against your usual \(Format.wpm(peak.overallNetWPM))).")
                    } else if model.daysWithData < Insights.peakMinimumDays {
                        EmptyNote(text: "Needs \(Insights.peakMinimumDays) days of typing sentences to say anything. \(model.daysWithData) so far.")
                    } else {
                        EmptyNote(text: "No two-hour window stands out yet.")
                    }
                }

                Card(title: "Active minutes by hour of day") {
                    Chart(0..<24, id: \.self) { hour in
                        BarMark(
                            x: .value("Hour", hour),
                            y: .value("Minutes", (model.byHour[hour]?.activeSeconds ?? 0) / 60),
                            width: .fixed(16)
                        )
                        .foregroundStyle(Color.accentColor)
                        .cornerRadius(2)
                    }
                    .chartXScale(domain: -0.5...23.5)
                    .chartXAxis { AxisMarks(values: Array(stride(from: 0, through: 21, by: 3))) { value in
                        AxisValueLabel { Text(Format.hour(value.as(Int.self) ?? 0)) }
                        AxisGridLine()
                    } }
                    .frame(height: 150)
                }

                if model.speedByDay.count > 1 {
                    // Code is scored in lines per minute, sentences in net words per minute.
                    let inLines = filtered == .token
                    let unit = inLines ? "Lines per minute" : "Net WPM"
                    Card(title: inLines ? "Lines per minute by day" : "Net speed in sentences by day") {
                        Chart(model.speedByDay, id: \.day) { entry in
                            let speed = (inLines ? entry.totals.linesPerMinute : entry.totals.netWPM) ?? 0
                            LineMark(x: .value("Day", String(entry.day.suffix(5))), y: .value(unit, speed))
                                .foregroundStyle(Color.accentColor)
                            PointMark(x: .value("Day", String(entry.day.suffix(5))), y: .value(unit, speed))
                                .foregroundStyle(Color.accentColor)
                        }
                        .chartXAxis { AxisMarks(preset: .aligned, values: .automatic(desiredCount: 8)) }
                        .frame(height: 150)
                    }
                }

                if model.modeFilter == nil {
                    // A mode with time at the keyboard but nothing typed is left out.
                    Card(title: "By mode") { ModeSplit(rows: model.byMode.filter { $0.totals.hasTyping }, chatBursts: model.chatBursts) }
                }
            }

            if let report = model.weeklyReport {
                LastWeekCard(report: report, model: model, shareCard: model.shareCard)
            }
        }
    }
}

/// The daily goal: today's progress, the streak, and the controls to set or clear it.
struct GoalCard: View {
    @ObservedObject var model: DashboardModel

    private static let offTag = "off"

    /// The target a kind starts at when the person picks it, and the size of one stepper click.
    private static func defaults(_ kind: DailyGoal.Kind) -> (target: Int, step: Int) {
        kind == .activeMinutes ? (60, 5) : (1500, 100)
    }

    private var kindBinding: Binding<String> {
        Binding(
            get: { model.settings.dailyGoal?.kind.rawValue ?? Self.offTag },
            set: { tag in
                let kind = DailyGoal.Kind(rawValue: tag)
                model.update { $0.dailyGoal = kind.map { DailyGoal(kind: $0, target: Self.defaults($0).target) } }
            }
        )
    }

    private func targetBinding(_ goal: DailyGoal) -> Binding<Int> {
        Binding(
            get: { goal.target },
            set: { value in
                let range = DailyGoal.targetRange(goal.kind)
                model.update { $0.dailyGoal = DailyGoal(kind: goal.kind, target: min(max(value, range.lowerBound), range.upperBound)) }
            }
        )
    }

    var body: some View {
        Card(title: "Daily goal") {
            if let status = model.goal {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(status.progress)").font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("of \(status.goal.target) \(status.goal.kind == .activeMinutes ? "minutes of active typing" : "correct words in sentences") today")
                        .foregroundStyle(.secondary)
                    if status.isMet {
                        Label("Met", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Spacer()
                    Label(status.streak > 0 ? status.streakText : "No streak yet", systemImage: "flame")
                        .foregroundStyle(status.streak > 0 ? Color.orange : Color.secondary)
                }
                GoalBar(fraction: status.fraction, met: status.isMet).frame(height: 6)
            } else {
                EmptyNote(text: "No daily goal. Pick one below to track progress and a streak.")
            }
            HStack(spacing: 12) {
                Picker("Goal", selection: kindBinding) {
                    Text("Off").tag(Self.offTag)
                    Text("Active minutes").tag(DailyGoal.Kind.activeMinutes.rawValue)
                    Text("Words").tag(DailyGoal.Kind.words.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                if let goal = model.settings.dailyGoal {
                    Stepper(value: targetBinding(goal), in: DailyGoal.targetRange(goal.kind), step: Self.defaults(goal.kind).step) {
                        Text("\(goal.target) \(goal.kind == .activeMinutes ? "minutes" : "words") a day").monospacedDigit()
                    }
                    .fixedSize()
                }
                Spacer()
            }
            if model.settings.dailyGoal != nil {
                Text("The streak counts days in a row on which the goal as it is now was met. While today's goal is not met yet, it runs through yesterday. Words are correct words in sentences; code does not count.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The weekly report: last complete week against the one before, and one tip.
struct LastWeekCard: View {
    let report: WeeklyReport
    /// Given when the card should carry the switch for the report's notification.
    var model: DashboardModel?
    var shareCard: ShareCard?

    var body: some View {
        Card(title: "Last week") {
            Text("\(report.week.from) to \(report.week.to), Monday to Sunday, against the week before")
                .font(.caption).foregroundStyle(.secondary)
            if report.hasData {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    ForEach(ReportText.lines(report), id: \.label) { line in
                        GridRow {
                            Text(line.label).foregroundStyle(.secondary)
                            Text(line.value).monospacedDigit()
                        }
                    }
                }
                if let tip = report.tip {
                    Label(tip.text, systemImage: "lightbulb")
                        .padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                }
                if let shareCard { ShareCardButton(card: shareCard).padding(.top, 4) }
            } else {
                EmptyNote(text: "No typing recorded in that week.")
            }
            if let model {
                Divider()
                WeeklyReportToggle(model: model)
            }
        }
    }
}

struct ModeSplit: View {
    let rows: [(mode: Mode, totals: Totals)]
    /// Bursts typed in Chat in the period: how many, and their median length.
    var chatBursts: (count: Int, medianSeconds: Double?) = (0, nil)

    var body: some View {
        let longest = rows.map(\.totals.activeSeconds).max() ?? 1
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Mode"); Text("Active"); Text(""); Text("Speed"); Text("Accuracy"); Text("Extra")
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(rows, id: \.mode.id) { row in
                GridRow {
                    HStack(spacing: 6) {
                        Circle().fill(ModeStyle.color(row.mode.id)).frame(width: 8, height: 8)
                        Text(row.mode.name)
                    }
                    Text(Format.duration(row.totals.activeSeconds)).monospacedDigit()
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ModeStyle.color(row.mode.id).opacity(0.75))
                            .frame(width: max(2, geometry.size.width * row.totals.activeSeconds / max(longest, 1)))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(minWidth: 120, maxHeight: 10)
                    Text(Format.speed(row.totals, rule: row.mode.wordRule)).monospacedDigit()
                    Text(Format.percent(row.totals.accuracy)).monospacedDigit()
                    Text(extra(row)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The PRD's per-mode extras that these aggregates support.
    private func extra(_ row: (mode: Mode, totals: Totals)) -> String {
        var parts: [String]
        switch row.mode.wordRule {
        case .token:
            let shortcuts = Format.percent(row.totals.shortcutRatio, digits: 0)
            let typing = Format.percent(row.totals.typingShare, digits: 0)
            parts = ["\(shortcuts) shortcuts", "\(typing) typing vs navigating"]
        case .dictionary:
            parts = ["\(row.totals.cleanWords) clean of \(row.totals.words) words"]
        }
        if row.mode.id == Mode.terminal.id {
            parts.append("\(Format.percent(row.totals.retypeRate)) retype rate")
        }
        if row.mode.id == Mode.chat.id, chatBursts.count > 0 {
            let median = chatBursts.medianSeconds.map { ", median \(Format.duration($0))" } ?? ""
            parts.append("\(chatBursts.count) bursts\(median)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Keyboard

struct KeyboardView: View {
    @ObservedObject var model: DashboardModel

    /// Keys need this many presses before an error rate is shown for them.
    static let minimumPresses = 20

    private struct KeySummary {
        var label: String
        var stat: KeyStat
    }

    /// Per physical key: summed stats, labelled with the character it produced most often.
    private var byKeyCode: [UInt16: KeySummary] {
        var result: [UInt16: KeySummary] = [:]
        // Rows arrive most-pressed first, so the first label seen for a key is its commonest character.
        for row in model.keys {
            if var existing = result[row.keyCode] {
                existing.stat.presses += row.stat.presses
                existing.stat.errors += row.stat.errors
                existing.stat.costSeconds += row.stat.costSeconds
                result[row.keyCode] = existing
            } else {
                // Letters are labelled from what the key produced, so other layouts show correctly.
                // Symbol keys keep their printed label: the commonest character may be a shifted one.
                let isLetter = row.char.first?.isLetter ?? false
                result[row.keyCode] = KeySummary(label: isLetter ? row.char.lowercased() : KeyboardLayout.printedLabel(row.keyCode, else: row.char), stat: row.stat)
            }
        }
        return result
    }

    private var symbolStat: KeyStat {
        model.keys.reduce(into: KeyStat()) { sum, row in
            guard let c = row.char.first, c.isPunctuation || c.isSymbol else { return }
            sum.presses += row.stat.presses
            sum.errors += row.stat.errors
        }
    }

    var body: some View {
        let summary = byKeyCode
        let worst = summary.values
            .filter { $0.stat.presses >= Self.minimumPresses && $0.stat.errors > 0 }
            .sorted { ($0.stat.errorRate ?? 0) > ($1.stat.errorRate ?? 0) }
        let maxRate = max(worst.first?.stat.errorRate ?? 0, 0.02)

        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Keyboard", model: model)
            if summary.isEmpty {
                EmptyNote(text: "No key presses recorded for this period.")
            } else {
                Card(title: "Error rate per key") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(KeyboardLayout.rows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 5) {
                                ForEach(row, id: \.code) { key in
                                    KeyCap(key: key, summary: summary[key.code].map { ($0.label, $0.stat) }, maxRate: maxRate)
                                }
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text("0%").font(.caption2).foregroundStyle(.secondary)
                        LinearGradient(colors: [KeyCap.heat(0), KeyCap.heat(1)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 120, height: 8).clipShape(Capsule())
                        Text(Format.percent(maxRate)).font(.caption2).foregroundStyle(.secondary)
                        Text("of presses came after correcting a slip: you meant this key and first hit another. Keys with under \(Self.minimumPresses) presses are not coloured.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }

                let symbols = symbolStat
                if symbols.presses > 0 {
                    Card(title: "Symbols and brackets") {
                        Text("\(Format.percent(symbols.errorRate.map { 1 - $0 })) of \(symbols.presses) symbol presses needed no correction.")
                    }
                }

                KeyboardComparisonCard(rows: model.keyboardStats)

                Card(title: "Keys that cost the most") {
                    if worst.isEmpty {
                        EmptyNote(text: "No key has enough presses and errors yet.")
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            GridRow { Text("Key"); Text("Presses"); Text("Error rate"); Text("Time lost") }
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(Array(worst.sorted { $0.stat.costSeconds > $1.stat.costSeconds }.prefix(8).enumerated()), id: \.offset) { _, key in
                                GridRow {
                                    Text(key.label).font(.body.monospaced())
                                    Text("\(key.stat.presses)").monospacedDigit()
                                    Text(Format.percent(key.stat.errorRate)).monospacedDigit()
                                    Text(Format.duration(key.stat.costSeconds)).monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct KeyCap: View {
    let key: KeyboardLayout.Key
    let summary: (label: String, stat: KeyStat)?
    let maxRate: Double

    static func heat(_ fraction: Double) -> Color {
        Color(hue: 0.11 - 0.11 * fraction, saturation: 0.25 + 0.6 * fraction, brightness: 0.98 - 0.1 * fraction)
    }

    var body: some View {
        let stat = summary?.stat
        let coloured = (stat?.presses ?? 0) >= KeyboardView.minimumPresses
        let rate = stat?.errorRate ?? 0
        VStack(spacing: 1) {
            Text(key.fixedLabel ?? summary.flatMap { $0.label.isEmpty ? nil : $0.label } ?? key.fallback)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
            Text(coloured && rate > 0 ? Format.percent(rate, digits: rate < 0.1 ? 1 : 0) : " ")
                .font(.system(size: 8)).monospacedDigit()
        }
        .foregroundStyle(coloured ? Color.black.opacity(0.8) : .secondary)
        .frame(width: 40 * key.width + 5 * (key.width - 1), height: 38)
        .background(coloured ? Self.heat(min(1, rate / maxRate)) : Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Key positions of an ANSI keyboard, by virtual key code. Labels come from what the keys produced.
enum KeyboardLayout {
    struct Key {
        var code: UInt16
        var fallback: String
        var width: CGFloat = 1
        var fixedLabel: String?
    }

    private static func keys(_ pairs: [(UInt16, String)]) -> [Key] {
        pairs.map { Key(code: $0.0, fallback: $0.1) }
    }

    /// The label printed on a US keyboard for a key, or `other` for keys not in the layout below.
    static func printedLabel(_ code: UInt16, else other: String) -> String {
        for row in rows {
            if let key = row.first(where: { $0.code == code }) { return key.fixedLabel ?? key.fallback }
        }
        return Format.keyLabel(other)
    }

    static let rows: [[Key]] = [
        keys([(50, "`"), (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"),
              (25, "9"), (29, "0"), (27, "-"), (24, "=")]),
        [Key(code: 48, fallback: "tab", width: 1.5, fixedLabel: "tab")]
            + keys([(12, "q"), (13, "w"), (14, "e"), (15, "r"), (17, "t"), (16, "y"), (32, "u"), (34, "i"),
                    (31, "o"), (35, "p"), (33, "["), (30, "]"), (42, "\\")]),
        keys([(0, "a"), (1, "s"), (2, "d"), (3, "f"), (5, "g"), (4, "h"), (38, "j"), (40, "k"), (37, "l"),
              (41, ";"), (39, "'")])
            + [Key(code: 36, fallback: "return", width: 1.8, fixedLabel: "return")],
        keys([(6, "z"), (7, "x"), (8, "c"), (9, "v"), (11, "b"), (45, "n"), (46, "m"), (43, ","), (47, "."), (44, "/")]),
        [Key(code: 49, fallback: "space", width: 6, fixedLabel: "space")],
    ]
}

// MARK: - Letter pairs

struct BigramsView: View {
    @ObservedObject var model: DashboardModel

    static let minimumCount = 5

    var body: some View {
        let rows = model.bigrams.filter { $0.stat.count >= Self.minimumCount && $0.stat.errors > 0 }
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Letter pairs", model: model, showsModeFilter: false)
            Text("Pairs of letters you meant to type one after the other, ranked by the time slips on them cost: the backspacing and retyping. A slip is charged to the pair you meant, not the one you hit. Pairs are counted across all modes.")
                .font(.callout).foregroundStyle(.secondary)
            if rows.isEmpty {
                EmptyNote(text: "No letter pair has at least \(Self.minimumCount) uses and one error in this period.")
            } else {
                Card(title: "Costliest pairs") {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 7) {
                        GridRow { Text("Pair"); Text("Typed"); Text("Errors"); Text("Error rate"); Text("Time lost"); Text("Avg gap") }
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(rows.prefix(15).enumerated()), id: \.element.bigram) { index, row in
                            GridRow {
                                Text(row.bigram)
                                    .font(.body.monospaced().weight(index < 5 ? .bold : .regular))
                                Text("\(row.stat.count)").monospacedDigit()
                                Text("\(row.stat.errors)").monospacedDigit()
                                Text(Format.percent(row.stat.errorRate)).monospacedDigit()
                                Text(Format.duration(row.stat.costSeconds)).monospacedDigit()
                                Text(row.stat.meanInterval.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "–").monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }
}
