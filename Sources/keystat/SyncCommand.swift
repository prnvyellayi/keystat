import Foundation
import KeystatCore
import KeystatStore

/// `--all-macs` on `today` and `week`: add what the other Macs wrote to the sync folder.
let allMacs = flag("--all-macs")

private let syncUsage = """
Usage: keystat sync                   Show whether sync is on, and the other Macs read
       keystat sync folder <path>     Sync through this folder (one in iCloud Drive works)
       keystat sync name <label>      Name this Mac in what it writes (default "Mac")
       keystat sync now               Write this Mac's file and read the others now
       keystat sync off               Stop syncing and delete what was read from other Macs
"""

private func resultJSON(_ result: FolderSync.Result) -> [String: Any] {
    [
        "rows_written": result.written,
        "macs_read": result.read.map { ["machine": $0.machine, "label": $0.label, "rows": $0.rows, "last_day": $0.lastDay ?? NSNull()] as [String: Any] },
        "refused": result.refused,
    ]
}

private func printResult(_ result: FolderSync.Result) {
    print("Wrote this Mac's \(result.written) hourly rows.")
    if result.read.isEmpty { print("No other Mac's file was read.") }
    for mac in result.read { print("Read \(mac.label): \(mac.rows) hourly rows\(mac.lastDay.map { ", up to \($0)" } ?? "").") }
    for refusal in result.refused { warn("REFUSED \(refusal)") }
}

func syncCommand() throws {
    let store = try openStore(mustExist: false)
    switch arguments.first {
    case nil:
        let state = try store.syncState()
        let macs = try store.syncedMachines()
        if json {
            try emit([
                "on": state.folder != nil, "folder": state.folder ?? NSNull(), "machine": state.machineID, "label": state.label,
                "last_attempt": state.lastAttempt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                "last_success": state.lastSuccess.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                "last_error": state.lastError ?? NSNull(), "refused": state.lastRefused,
                "other_macs": macs.map { ["machine": $0.machine, "label": $0.label, "rows": $0.rows, "last_day": $0.lastDay ?? NSNull()] as [String: Any] },
            ] as [String: Any])
        } else {
            guard let folder = state.folder else {
                print("Sync is off. Choose a folder with `keystat sync folder <path>`.")
                return
            }
            print("Sync folder  \(folder)")
            print("This Mac     \(state.label) (\(SyncFile.fileName(machine: state.machineID)))")
            print("Last sync    \(state.lastSuccess.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "never")")
            if macs.isEmpty { print("Other Macs   none read yet") }
            for mac in macs { print("Other Mac    \(mac.label): \(mac.rows) hourly rows\(mac.lastDay.map { ", up to \($0)" } ?? "")") }
            print("The agent syncs every 15 minutes while it runs. See all Macs with `keystat today --all-macs`.")
        }
        if let error = state.lastError { warn("The last sync FAILED: \(error)") }
        if !json { for refusal in state.lastRefused { warn("REFUSED \(refusal)") } }
    case "folder":
        guard arguments.count == 2 else { throw CLIError(message: syncUsage, code: 2) }
        let path = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath).standardizedFileURL.path
        do { try FolderSync.validate(folder: path) } catch { throw CLIError(message: "\(error)") }
        try store.updateSyncState { $0.folder = path }
        let result: FolderSync.Result
        do { result = try FolderSync(store: store).run() } catch { throw CLIError(message: "The folder is set, but the first sync FAILED. \(error)") }
        if json {
            var object = resultJSON(result)
            object["folder"] = path
            try emit(object)
        } else {
            print("Syncing through \(path).")
            printResult(result)
        }
    case "name":
        guard arguments.count == 2, let label = SyncFile.cleanLabel(arguments[1]) else {
            throw CLIError(message: "\(syncUsage)\nThe label is 1 to \(SyncFile.maximumLabelLength) characters.", code: 2)
        }
        let state = try store.updateSyncState { $0.label = label }
        if json { try emit(["label": label]) } else {
            print("This Mac is now \"\(label)\"." + (state.folder == nil ? "" : " Other Macs see the name after the next sync."))
        }
    case "now":
        guard arguments.count == 1 else { throw CLIError(message: syncUsage, code: 2) }
        let result: FolderSync.Result
        do { result = try FolderSync(store: store).run() } catch { throw CLIError(message: "Sync FAILED. \(error)") }
        if json { try emit(resultJSON(result)) } else { printResult(result) }
        if !result.refused.isEmpty { throw CLIError(message: "\(result.refused.count) file\(result.refused.count == 1 ? " was" : "s were") refused; the rest synced.") }
    case "off":
        guard arguments.count == 1 else { throw CLIError(message: syncUsage, code: 2) }
        let left = try FolderSync(store: store).turnOff()
        if json {
            try emit(["on": false, "own_file_left_in_folder": left ?? NSNull()] as [String: Any])
        } else {
            print("Sync is off. Everything read from other Macs was deleted from this Mac.")
            if let left { print("This Mac's file is still in the folder, so your other Macs keep counting it. Delete it to stop that: \(left)") }
        }
    default:
        throw CLIError(message: syncUsage, code: 2)
    }
}

// MARK: - `--all-macs`

/// This Mac and each other Mac over a range, for the summaries.
private func macRows(_ store: Store, _ range: DayRange, own byMode: [String: Totals]) throws -> [(label: String, machine: String, thisMac: Bool, byMode: [String: Totals])] {
    let state = try store.syncState()
    return [(state.label, state.machineID, true, byMode)] + (try store.syncedTotalsByMode(in: range)).map { ($0.label, $0.machine, false, $0.byMode) }
}

private func sum(_ byMode: [String: Totals]) -> Totals { byMode.values.reduce(.zero, +) }

/// Adds `all_macs` to a JSON summary when `--all-macs` was given.
func addAllMacs(_ object: inout [String: Any], _ store: Store, _ range: DayRange, own byMode: [String: Totals], _ rules: ModeRules) throws {
    guard allMacs else { return }
    let rows = try macRows(store, range, own: byMode)
    var combined: [String: Totals] = [:]
    for row in rows { combined.merge(row.byMode, uniquingKeysWith: +) }
    func entry(_ byMode: [String: Totals]) -> [String: Any] {
        var object = summary(sum(byMode))
        object.merge(splitJSON(byMode, rules)) { _, new in new }
        return object
    }
    var total = entry(combined)
    total["macs"] = rows.count
    object["all_macs"] = [
        "sync_on": try store.syncState().folder != nil,
        "macs": rows.map { row -> [String: Any] in
            var object = entry(row.byMode)
            object["label"] = row.label
            object["machine"] = row.machine
            object["this_mac"] = row.thisMac
            return object
        },
        "total": total,
    ] as [String: Any]
}

/// Prints the per-Mac lines and the total when `--all-macs` was given.
func printAllMacs(_ store: Store, _ range: DayRange, own byMode: [String: Totals], _ rules: ModeRules) throws {
    guard allMacs else { return }
    let rows = try macRows(store, range, own: byMode)
    print("\nAll Macs")
    if try store.syncState().folder == nil {
        print("  Sync is off, so only this Mac is known. Choose a folder with `keystat sync folder <path>`.")
    } else if rows.count == 1 {
        print("  No other Mac has been read from the sync folder yet.")
    }
    var combined: [String: Totals] = [:]
    for row in rows {
        combined.merge(row.byMode, uniquingKeysWith: +)
        let totals = sum(row.byMode)
        let name = row.label + (row.thisMac ? " (this Mac)" : "")
        print("  \(pad(name, 22))" + (totals.isEmpty ? "  no typing in this period" : headline(totals, row.byMode, rules)))
    }
    print("  \(pad("Total", 22))" + (sum(combined).isEmpty ? "  no typing in this period" : headline(sum(combined), combined, rules)))
}
