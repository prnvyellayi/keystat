import KeystatCore
import KeystatStore
import SwiftUI

/// What the Boards section shows: the rankings `keystat-sync ranks` last saved. The dashboard
/// never connects to anything; its buttons start `keystat-sync` and read the file again.
/// Main thread only.
final class BoardsModel: ObservableObject {
    @Published private(set) var cache: BoardsCache?
    /// The registered handle, when there is one. The secret is never kept here.
    @Published private(set) var handle: String?
    /// What is running right now, for the progress line.
    @Published private(set) var busy: String?
    /// How the last action went wrong, if it did.
    @Published private(set) var failure: String?

    private let databaseURL: URL
    private let files: BoardsFiles
    private let queue = DispatchQueue(label: "app.keystat.boards-dashboard", qos: .userInitiated)

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
        files = BoardsFiles(databaseURL: databaseURL)
        reload()
    }

    func reload() {
        cache = files.loadCache()
        let credentials = try? files.loadCredentials()
        handle = credentials?.isRegistered == true ? credentials?.handle : nil
    }

    /// Runs `keystat-sync` once per argument list, in order, stopping at the first that fails.
    func run(_ commands: [[String]], doing label: String) {
        guard busy == nil else { return }
        busy = label
        failure = nil
        let databaseURL = self.databaseURL
        queue.async {
            var problem: String?
            for arguments in commands {
                let result = SyncTool.run(arguments, databaseURL: databaseURL, capture: true)
                if result.status != 0 {
                    let line = result.output.split(separator: "\n").first.map(String.init) ?? "it stopped with status \(result.status)"
                    problem = BoardsCache.printable(line, limit: 300)
                    break
                }
            }
            DispatchQueue.main.async {
                self.busy = nil
                self.failure = problem
                self.reload()
            }
        }
    }
}

public struct BoardsView: View {
    @StateObject private var model: BoardsModel
    @State private var boardCode = ""
    @State private var allTime = false
    @State private var mode: String
    @State private var metric: String
    @State private var confirmingLeave = false
    @State private var newHandle = ""

    /// `databaseURL` names the data folder: the rankings file sits beside the database. `mode`
    /// and `metric` are what the pickers start on.
    public init(databaseURL: URL, mode: String = "all", metric: String = "speed") {
        _model = StateObject(wrappedValue: BoardsModel(databaseURL: databaseURL))
        _mode = State(initialValue: mode)
        _metric = State(initialValue: metric)
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Boards").font(.title2.weight(.semibold))
                Spacer()
                if let cache = model.cache {
                    Text("Updated \(Self.time.string(from: cache.fetchedAt))").font(.caption).foregroundStyle(.secondary)
                }
                if model.handle != nil || model.cache != nil {
                    Button("Refresh") { model.run([["ranks"]], doing: "Fetching rankings…") }
                        .disabled(model.busy != nil)
                }
            }
            Label(Boards.notice, systemImage: "party.popper")
                .font(.callout.weight(.medium))

            if let busy = model.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if let cache = model.cache {
                rankings(cache)
            } else {
                introduction
            }
            SharedCard()
        }
    }

    // MARK: - Not set up, or nothing fetched yet

    @ViewBuilder private var introduction: some View {
        if let handle = model.handle {
            Card(title: "No rankings fetched yet") {
                Text("You are registered as \(handle). Press Refresh, or run the command below, to fetch your boards.")
                CommandLine_(text: "keystat board")
            }
        } else {
            Card(title: "Leaderboards are opt-in") {
                Text("A board ranks people on real-work typing, per week and per mode: by speed, by accuracy and by how many days they met their goal. You are on no board, and nothing leaves this Mac, until you register a handle and join one.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Nobody on a board has extra powers or sees more than the ranked list. You can hide your rank and stay a member, and you can delete everything you sent.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
                Text("Pick a handle to join the global board:").padding(.top, 4)
                HStack {
                    TextField("handle", text: $newHandle)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .onSubmit(signUp)
                    Button("Join the global board", action: signUp)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy != nil || !Boards.isValidHandle(newHandle))
                }
                Text("A handle is public: 3 to 24 letters, digits, _ or -. Joining sends your last \(Boards.pushDays) days of totals now and keeps them up to date hourly. `keystat board preview` in Terminal prints exactly what is sent, and sends nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Or in Terminal:").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                CommandLine_(text: "keystat board register <handle>")
                CommandLine_(text: "keystat board join global")
            }
        }
    }

    /// Registers the handle, joins the global board, sends the recent days and fetches the
    /// rankings. Each step is `keystat-sync`, the only part of Keystat that uses the network.
    private func signUp() {
        guard Boards.isValidHandle(newHandle) else { return }
        model.run(
            [["register", newHandle], ["join", "global"], ["push"], ["ranks"]],
            doing: "Joining the global board as \(newHandle)…"
        )
    }

    // MARK: - Rankings

    private func board(in cache: BoardsCache) -> BoardsCache.Board? {
        cache.boards.first { $0.code == boardCode } ?? cache.boards.first
    }

    private func formatted(_ value: Double?) -> String {
        guard let value else { return "–" }
        switch metric {
        case "accuracy": return String(format: "%.1f%%", value * 100)
        case "consistency": return "\(Int(value)) day\(Int(value) == 1 ? "" : "s") on goal"
        default: return String(format: "%.1f wpm", value)
        }
    }

    private var metricNote: String {
        switch metric {
        case "accuracy": return "Accuracy across the period, weighted by active minutes."
        case "consistency": return "Days in the period on which the daily goal was met."
        default: return "The median of each day's median burst speed, so one lucky run does not win."
        }
    }

    @ViewBuilder private func rankings(_ cache: BoardsCache) -> some View {
        if let board = board(in: cache) {
            // Two rows, so the pickers fit the window at its narrowest.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Board", selection: Binding(get: { board.code }, set: { boardCode = $0 })) {
                        ForEach(cache.boards) { Text($0.name.isEmpty ? $0.code : $0.name).tag($0.code) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    Picker("Period", selection: $allTime) {
                        Text("This week").tag(false)
                        Text("All time").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                }
                HStack(spacing: 10) {
                    Picker("Mode", selection: $mode) {
                        Text("All modes").tag("all")
                        ForEach(Mode.builtIn) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    Picker("Metric", selection: $metric) {
                        Text("Speed").tag("speed")
                        Text("Accuracy").tag("accuracy")
                        Text("Consistency").tag("consistency")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 280)
                }
            }

            Card(title: "\(board.name.isEmpty ? board.code : board.name) · \(allTime ? "all time" : "week \(cache.week)")") {
                if let view = board.view(week: allTime ? "all" : cache.week, mode: mode, metric: metric) {
                    Text(metricNote).font(.caption).foregroundStyle(.secondary)
                    if view.rows.isEmpty {
                        EmptyNote(text: "Nobody is ranked here yet. It takes \(Boards.minimumActiveMinutes) active minutes in the \(allTime ? "period" : "week") and mode.")
                    }
                    ForEach(Array(view.rows.enumerated()), id: \.offset) { _, row in
                        RankRow(rank: String(row.rank), handle: row.handle, value: formatted(row.value),
                                minutes: row.activeMinutes, isYou: row.handle == cache.handle)
                    }
                    if !view.you.ranked {
                        Divider()
                        RankRow(rank: "–", handle: cache.handle, value: formatted(view.you.value),
                                minutes: view.you.activeMinutes, isYou: true)
                        // While hidden, the server still says which place the caller would hold.
                        Text(view.you.hidden && view.you.rank != nil
                            ? "Your rank is hidden from others. You would be number \(view.you.rank ?? 0)."
                            : "Not ranked: \(view.you.reason ?? "no reason given").")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    EmptyNote(text: "This view has not been fetched. Press Refresh.")
                }
            }

            HStack(spacing: 10) {
                Button(cache.hidden ? "Show my rank" : "Hide my rank") {
                    model.run([["hide", cache.hidden ? "off" : "on"], ["ranks"]], doing: cache.hidden ? "Showing your rank…" : "Hiding your rank…")
                }
                Button("Leave \(board.name.isEmpty ? board.code : board.name)…", role: .destructive) { confirmingLeave = true }
                Spacer()
            }
            .disabled(model.busy != nil)
            .confirmationDialog("Leave \(board.name.isEmpty ? board.code : board.name)?", isPresented: $confirmingLeave) {
                Button("Leave", role: .destructive) {
                    model.run([["leave", board.code], ["ranks"]], doing: "Leaving the board…")
                }
            } message: {
                Text(cache.boards.count == 1
                    ? "This is your only board, so the server deletes every day you sent."
                    : "You stay on your other boards.")
            }
            Text(cache.hidden
                ? "Your rank is hidden on every board. You are still a member and still see your own figure."
                : "Hiding keeps you on your boards and takes you out of every ranked list.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("To join with a code: keystat board join <code>. To create one: keystat board create <name>. To delete everything you sent: keystat board delete-me.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else {
            Card(title: "You are on no board") {
                Text("You are registered as \(cache.handle), and nothing is being sent. Join the board of everyone who opted in, or make one for people you invite:")
                    .fixedSize(horizontal: false, vertical: true)
                CommandLine_(text: "keystat board join global")
                CommandLine_(text: "keystat board create <name>")
            }
        }
    }
}

/// One line of a ranked list. The caller's own line is tinted and tagged.
private struct RankRow: View {
    let rank: String
    let handle: String
    let value: String
    let minutes: Double
    let isYou: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(rank).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Text(handle).fontWeight(isYou ? .semibold : .regular).lineLimit(1)
            if isYou {
                Text("You").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.25), in: Capsule())
            }
            Spacer()
            Text("\(Int(minutes.rounded())) min").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Text(value).monospacedDigit().frame(width: 130, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(isYou ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A command to type, selectable so it can be copied.
private struct CommandLine_: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// The exact list of what a board is sent, and what never is.
private struct SharedCard: View {
    var body: some View {
        Card(title: "What is shared, and nothing else") {
            ForEach(Boards.shared, id: \.self) { line in
                Label(line, systemImage: "arrow.up.right.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(Boards.neverShared).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Sent only while you are on a board, for the last \(Boards.pushDays) days. `keystat board preview` prints the exact data.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
