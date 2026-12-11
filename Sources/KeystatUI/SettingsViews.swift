import AppKit
import KeystatCore
import KeystatStore
import SwiftUI

// MARK: - Apps & modes

struct AppsView: View {
    @ObservedObject var model: DashboardModel
    @State private var selectedApp = ""
    @State private var selectedTarget = "prose"

    private static let excludeTag = "__excluded__"

    private struct RunningApp: Identifiable {
        var id: String
        var name: String
    }

    private var runningApps: [RunningApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { RunningApp(id: $0, name: app.localizedName ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var userRules: [(bundleID: String, target: String)] {
        let overrides = model.settings.rules.overrides.map { ($0.key, model.mode(id: $0.value).name) }
        let excluded = model.settings.rules.excluded.map { ($0, "Excluded") }
        return (overrides + excluded).sorted { $0.0 < $1.0 }.map { (bundleID: $0.0, target: $0.1) }
    }

    private static let defaultBreakMinutes = 50

    /// The agent asks macOS for permission to notify when reminders are turned on, and reports the
    /// answer a moment later. Read it back so the card can say whether reminders will arrive.
    private func awaitBreakStatus() {
        for delay in [1.0, 4.0, 15.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak model] in model?.reloadAgent() }
        }
    }

    private var thresholdBinding: Binding<Double> {
        Binding(
            get: { model.settings.gapThreshold },
            set: { value in model.update { $0.gapThreshold = value.rounded() } }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apps & modes").font(.title2.weight(.semibold))

            Card(title: "Capture") {
                HStack {
                    Text("A pause longer than")
                    Slider(value: thresholdBinding, in: UserSettings.gapRange, step: 1).frame(width: 180)
                    Text("\(Int(model.settings.gapThreshold)) s ends a typing burst.").monospacedDigit()
                }
                Toggle("Open Keystat at login", isOn: Binding(
                    get: { model.settings.launchAtLogin },
                    set: { value in model.update { $0.launchAtLogin = value } }
                ))
                if let status = model.agent?.loginItemStatus {
                    Text("Login item: \(status)").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack(spacing: 12) {
                    Toggle("Remind me to take a break", isOn: Binding(
                        get: { model.settings.breakAfterMinutes != nil },
                        set: { on in
                            model.update { $0.breakAfterMinutes = on ? Self.defaultBreakMinutes : nil }
                            awaitBreakStatus()
                        }
                    ))
                    if let minutes = model.settings.breakAfterMinutes {
                        Stepper(value: Binding(
                            get: { minutes },
                            set: { value in model.update { $0.breakAfterMinutes = BreakTracker.clamp(value) } }
                        ), in: BreakTracker.allowedMinutes, step: 5) {
                            Text("after \(minutes) minutes at the keyboard").monospacedDigit()
                        }
                        .fixedSize()
                    }
                }
                if model.settings.breakAfterMinutes != nil {
                    let status = model.agent?.breakReminderStatus
                    Text("A notification, counted from keyboard use with no gap over 5 minutes, not from the clock. Notifications: \(status ?? "unknown; the agent has not reported yet").")
                        .font(.caption).foregroundStyle(status == "on" ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FatigueToggle(model: model)
            }

            Card(title: "Your rules") {
                if userRules.isEmpty {
                    EmptyNote(text: "No rules of your own. The defaults below apply.")
                } else {
                    ForEach(userRules, id: \.bundleID) { rule in
                        HStack {
                            Text(rule.bundleID).font(.callout.monospaced())
                            Spacer()
                            Text(rule.target).foregroundStyle(rule.target == "Excluded" ? .red : .primary)
                            Button("Remove") { model.update { $0.rules.reset(bundleID: rule.bundleID) } }
                                .buttonStyle(.link)
                        }
                    }
                }
                Divider()
                HStack {
                    Picker("App", selection: $selectedApp) {
                        Text("Choose a running app").tag("")
                        ForEach(runningApps) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                    Picker("Target", selection: $selectedTarget) {
                        ForEach(model.settings.rules.allModes) { Text($0.name).tag($0.id) }
                        Divider()
                        Text("Excluded: record nothing").tag(Self.excludeTag)
                    }
                    .labelsHidden()
                    .frame(width: 220)
                    Button("Add rule") {
                        let app = selectedApp
                        let target = selectedTarget
                        model.update { settings in
                            if target == Self.excludeTag {
                                settings.rules.exclude(bundleID: app)
                            } else if let mode = settings.rules.mode(id: target) {
                                settings.rules.assign(bundleID: app, to: mode)
                            }
                        }
                    }
                    .disabled(selectedApp.isEmpty)
                }
            }

            Card(title: "Defaults") {
                ForEach(ModeRules.defaultApps, id: \.0.id) { mode, patterns in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(ModeStyle.color(mode.id)).frame(width: 8, height: 8)
                        Text(mode.name).frame(width: 70, alignment: .leading)
                        Text(patterns.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text("Excluded").frame(width: 70, alignment: .leading)
                    Text(ModeRules.defaultExcluded.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text("Any other app is measured as Other. Password fields are never measured: macOS blocks key listening while one is focused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - What we store

struct StoreView: View {
    @ObservedObject var model: DashboardModel
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What we store").font(.title2.weight(.semibold))

            Card(title: "The rules") {
                PrivacyRulesList()
            }

            Card(title: "Your database, right now") {
                Text("\(model.store.url.path) · \(ByteCountFormatter.string(fromByteCount: Int64(model.sizeOnDisk), countStyle: .file))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                ForEach(model.inventory, id: \.table) { table in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(table.title).font(.subheadline.weight(.semibold))
                            Text(rowSummary(table)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(table.explanation).font(.callout).foregroundStyle(.secondary)
                        if let sample = model.samples[table.table], !sample.rows.isEmpty {
                            SampleTable(sample: sample)
                        }
                    }
                    .padding(.top, 6)
                }
                Text("Those tables, plus your settings, are the whole database. The rows shown are the newest ones, exactly as saved.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Label("Delete all data…", systemImage: "trash")
            }
            .confirmationDialog("Delete every stored count and timing?", isPresented: $confirmingDelete) {
                Button("Delete all data", role: .destructive) { model.deleteAllData() }
            } message: {
                Text("This cannot be undone. Your settings and app rules are kept.")
            }
        }
    }

    private func rowSummary(_ table: TableInventory) -> String {
        guard table.rows > 0 else { return "empty" }
        let days = table.firstDay == table.lastDay
            ? (table.firstDay ?? "")
            : "\(table.firstDay ?? "") to \(table.lastDay ?? "")"
        return "\(table.rows) rows · \(days)"
    }
}

struct SampleTable: View {
    let sample: TableSample

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                GridRow { ForEach(sample.columns, id: \.self) { Text($0).foregroundStyle(.secondary) } }
                ForEach(Array(sample.rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, value in Text(Self.display(value)) } }
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .padding(8)
        }
        .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    /// Shortens long decimals and makes whitespace characters visible.
    static func display(_ value: String) -> String {
        switch value {
        case " ": return "␣"
        case "\n": return "⏎"
        case "\t": return "⇥"
        default: break
        }
        if value.contains("."), let number = Double(value) { return String(format: "%.2f", number) }
        return value
    }
}

struct PrivacyRulesList: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(PrivacyRules.rules.enumerated()), id: \.offset) { index, rule in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(rule).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Onboarding

/// Shown before the system permission prompt, as the PRD requires.
public struct OnboardingView: View {
    let permissionGranted: Bool
    let onContinue: () -> Void
    let onQuit: () -> Void

    public init(permissionGranted: Bool, onContinue: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.permissionGranted = permissionGranted
        self.onContinue = onContinue
        self.onQuit = onQuit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "keyboard").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Before Keystat measures anything").font(.title2.weight(.semibold))
                    Text("It counts how you type. It never keeps what you type.").foregroundStyle(.secondary)
                }
            }
            PrivacyRulesList()
            Divider()
            Text(PrivacyRules.inputMonitoringReason).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Quit", action: onQuit)
                Spacer()
                Button(permissionGranted ? "Agree and start" : "Agree and open System Settings", action: onContinue)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
    }
}
