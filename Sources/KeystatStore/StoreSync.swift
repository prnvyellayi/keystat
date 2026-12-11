import Foundation
import KeystatCore

/// What this Mac remembers about folder sync. Kept in the key-value table, apart from settings.
public struct SyncState: Codable, Equatable, Sendable {
    /// A random id for this Mac, made the first time it is needed. It names this Mac's file.
    public var machineID: String
    /// The folder this Mac writes its file to and reads the others from. Nil means sync is off.
    public var folder: String?
    public var label = SyncFile.defaultLabel
    /// When a sync was last tried, whether or not it worked.
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    /// Why the last sync failed, or nil if it worked.
    public var lastError: String?
    /// Files the last sync would not read, with the reason for each.
    public var lastRefused: [String] = []
}

/// One of the person's other Macs, as last read from the sync folder.
public struct SyncedMachine: Equatable, Sendable {
    public var machine: String
    public var label: String
    public var rows: Int
    public var lastDay: String?
}

extension Store {
    private static let syncKey = "sync"

    /// Reads the state, making this Mac's id if there is none. Call inside a transaction.
    private func loadOrCreateSyncState() throws -> SyncState {
        if let data = try value(Self.syncKey), let state = try? JSONDecoder().decode(SyncState.self, from: data),
           SyncFile.isMachineID(state.machineID) {
            return state
        }
        let state = SyncState(machineID: SyncFile.newMachineID())
        try setValue(Self.syncKey, state)
        return state
    }

    /// The sync state, creating this Mac's id if it has none yet.
    public func syncState() throws -> SyncState {
        try db.transaction { try loadOrCreateSyncState() }
    }

    @discardableResult
    public func updateSyncState(_ change: (inout SyncState) -> Void) throws -> SyncState {
        try db.transaction {
            var state = try loadOrCreateSyncState()
            let machineID = state.machineID
            change(&state)
            state.machineID = machineID   // the id never changes once made
            try setValue(Self.syncKey, state)
            return state
        }
    }

    /// Replaces everything held for one other Mac with `rows`, all or nothing.
    public func replaceSynced(machine: String, label: String, rows: [(key: HourKey, totals: Totals)]) throws {
        try db.transaction {
            try db.run("DELETE FROM synced_hourly WHERE machine = ?", [.text(machine)])
            for row in rows {
                let t = row.totals
                try db.run("""
                INSERT INTO synced_hourly(machine, label, day, hour, mode, active_s, chars, deleted, words, clean_words,
                    nav_keys, shortcut_keys, nav_s, correction_s, iki_n, iki_sum, iki_sumsq, clean_chars, session_s, lines)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [
                    .text(machine), .text(label), .text(row.key.day), .int(row.key.hour), .text(row.key.modeID),
                    .double(t.activeSeconds), .int(t.chars), .int(t.deleted), .int(t.words), .int(t.cleanWords),
                    .int(t.navKeys), .int(t.shortcutKeys), .double(t.navSeconds), .double(t.correctionSeconds),
                    .int(t.ikiCount), .double(t.ikiSum), .double(t.ikiSumSq),
                    .int(t.cleanChars), .double(t.sessionSeconds), .int(t.lines),
                ])
            }
        }
    }

    public func deleteSynced(machine: String) throws {
        try db.run("DELETE FROM synced_hourly WHERE machine = ?", [.text(machine)])
    }

    /// Removes every row that came from another Mac.
    public func deleteAllSynced() throws {
        try db.run("DELETE FROM synced_hourly")
    }

    /// The other Macs there are rows for, by label.
    public func syncedMachines() throws -> [SyncedMachine] {
        try db.query("""
        SELECT machine, MAX(label), COUNT(*), MAX(day) FROM synced_hourly GROUP BY machine ORDER BY MAX(label), machine
        """) {
            SyncedMachine(machine: $0.text(0), label: $0.text(1), rows: $0.int(2), lastDay: $0.isNull(3) ? nil : $0.text(3))
        }
    }

    /// Each other Mac's totals per mode over a range of days, by label.
    public func syncedTotalsByMode(in range: DayRange) throws -> [(machine: String, label: String, byMode: [String: Totals])] {
        // The sync file carries a fixed set of fields, so this table has its own column list: it
        // does not grow when the local hourly table gains a column.
        let rows = try db.query("""
        SELECT machine, MAX(label), mode,
            SUM(active_s), SUM(chars), SUM(deleted), SUM(words), SUM(clean_words), SUM(nav_keys),
            SUM(shortcut_keys), SUM(nav_s), SUM(correction_s), SUM(iki_n), SUM(iki_sum), SUM(iki_sumsq),
            SUM(clean_chars), SUM(session_s), SUM(lines)
        FROM synced_hourly WHERE day BETWEEN ? AND ?
        GROUP BY machine, mode ORDER BY MAX(label), machine, mode
        """, [.text(range.from), .text(range.to)]) { row -> (machine: String, label: String, mode: String, totals: Totals) in
            var t = Totals()
            t.activeSeconds = row.double(3)
            t.chars = row.int(4)
            t.deleted = row.int(5)
            t.words = row.int(6)
            t.cleanWords = row.int(7)
            t.navKeys = row.int(8)
            t.shortcutKeys = row.int(9)
            t.navSeconds = row.double(10)
            t.correctionSeconds = row.double(11)
            t.ikiCount = row.int(12)
            t.ikiSum = row.double(13)
            t.ikiSumSq = row.double(14)
            t.cleanChars = row.int(15)
            t.sessionSeconds = row.double(16)
            t.lines = row.int(17)
            return (machine: row.text(0), label: row.text(1), mode: row.text(2), totals: t)
        }
        var result: [(machine: String, label: String, byMode: [String: Totals])] = []
        for row in rows {
            if result.last?.machine != row.machine { result.append((row.machine, row.label, [:])) }
            result[result.count - 1].byMode[row.mode] = row.totals
        }
        return result
    }
}

/// Sync between a person's Macs through a folder they choose (iCloud Drive works). Each Mac writes
/// one file of its hourly totals there and reads the other Macs' files. This is file reading and
/// writing only; whatever carries the folder between Macs is not Keystat.
public struct FolderSync {
    /// How often the agent syncs while a folder is set.
    public static let interval: TimeInterval = 15 * 60

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case off
        case folderMissing(String)
        case cannotWrite(String)

        public var description: String {
            switch self {
            case .off: return "Sync is off. Choose a folder with `keystat sync folder <path>`."
            case .folderMissing(let path): return "The sync folder \(path) does not exist or is not a folder."
            case .cannotWrite(let reason): return "Could not write this Mac's file to the sync folder: \(reason)"
            }
        }
    }

    public struct Result: Equatable {
        /// Rows written to this Mac's file.
        public var written = 0
        /// Other Macs read, with the rows taken from each.
        public var read: [SyncedMachine] = []
        /// Files not read, with the reason: "<file name>: <reason>".
        public var refused: [String] = []
    }

    private let store: Store

    public init(store: Store) {
        self.store = store
    }

    /// Checks that `path` can be a sync folder: an existing folder this user can write to.
    public static func validate(folder path: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Failure.folderMissing(path)
        }
        guard FileManager.default.isWritableFile(atPath: path) else { throw Failure.cannotWrite("the folder is not writable") }
    }

    /// Writes this Mac's file, then takes in every other Mac's. The outcome, good or bad, is
    /// recorded in the sync state.
    @discardableResult
    public func run(now: Date = Date()) throws -> Result {
        do {
            let result = try sync(now: now)
            try store.updateSyncState {
                $0.lastAttempt = now
                $0.lastSuccess = now
                $0.lastError = nil
                $0.lastRefused = result.refused
            }
            return result
        } catch Failure.off {
            throw Failure.off
        } catch {
            try? store.updateSyncState {
                $0.lastAttempt = now
                $0.lastError = "\(error)"
            }
            throw error
        }
    }

    /// Runs a sync if a folder is set and none was tried in the last `interval`. Returns nil when
    /// there was nothing to do.
    public func runIfDue(now: Date = Date()) throws -> Result? {
        let state = try store.syncState()
        guard state.folder != nil else { return nil }
        if let last = state.lastAttempt, now.timeIntervalSince(last) < Self.interval, now >= last { return nil }
        return try run(now: now)
    }

    private func sync(now: Date) throws -> Result {
        let state = try store.syncState()
        guard let path = state.folder else { throw Failure.off }
        try Self.validate(folder: path)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        var result = Result()

        // This Mac's file: every stored hour. Written to a temporary file and moved into place,
        // so another Mac never reads half of it.
        let rows = try store.hourlyRows(in: DayRange(from: "0000-00-00", to: "9999-99-99"))
        let own = SyncFile(machine: state.machineID, label: state.label, written: now, rows: rows)
        let ownURL = folder.appendingPathComponent(SyncFile.fileName(machine: state.machineID))
        do {
            try own.encoded().write(to: ownURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ownURL.path)
        } catch {
            throw Failure.cannotWrite(error.localizedDescription)
        }
        result.written = rows.count

        // Everyone else's. A file that fails any check is refused whole, and what was read from
        // that Mac before is kept.
        var present = Set<String>()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        for name in names where name.hasPrefix("keystat-") && name.hasSuffix(".json") {
            guard let machine = SyncFile.machine(fromFileName: name) else {
                result.refused.append("\(name): its name does not hold a machine id")
                continue
            }
            if machine == state.machineID { continue }
            present.insert(machine)
            let url = folder.appendingPathComponent(name)
            do {
                let file = try SyncFile.parse(try Self.contents(of: url), expectedMachine: machine, now: now)
                try store.replaceSynced(machine: file.machine, label: file.label, rows: file.rows)
                result.read.append(SyncedMachine(machine: file.machine, label: file.label, rows: file.rows.count, lastDay: file.rows.map(\.key.day).max()))
            } catch let refusal as SyncFile.Refusal {
                result.refused.append("\(name): \(refusal)")
            } catch let refusal as FileRefusal {
                result.refused.append("\(name): \(refusal.reason)")
            }
        }
        // A Mac whose file is gone from the folder has left; its rows go too.
        for known in try store.syncedMachines() where !present.contains(known.machine) {
            try store.deleteSynced(machine: known.machine)
        }
        return result
    }

    private struct FileRefusal: Error {
        var reason: String
    }

    /// Reads a file from the folder, if it is a plain file of a sane size. A link is not followed:
    /// it could point anywhere.
    private static func contents(of url: URL) throws -> Data {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            throw FileRefusal(reason: "not a regular file")
        }
        guard let size = attributes[.size] as? Int, size <= SyncFile.maximumBytes else {
            throw SyncFile.Refusal.tooLarge
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw FileRefusal(reason: "could not be read")
        }
        return data
    }

    /// Turns sync off: nothing more is read or written, and every row read from other Macs is
    /// deleted. This Mac's own file is left in the folder; the returned path says where it is, if
    /// it is there, so the person can remove it.
    @discardableResult
    public func turnOff() throws -> String? {
        let state = try store.syncState()
        var leftBehind: String?
        if let path = state.folder {
            let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(SyncFile.fileName(machine: state.machineID))
            if FileManager.default.fileExists(atPath: url.path) { leftBehind = url.path }
        }
        try store.deleteAllSynced()
        try store.updateSyncState {
            $0.folder = nil
            $0.lastAttempt = nil
            $0.lastSuccess = nil
            $0.lastError = nil
            $0.lastRefused = []
        }
        return leftBehind
    }
}
