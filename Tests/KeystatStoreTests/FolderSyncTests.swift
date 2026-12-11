import XCTest
import KeystatCore
@testable import KeystatStore

/// Two Macs, each with a database of its own, sharing one folder.
final class FolderSyncTests: XCTestCase {
    private var directory: URL!
    private var folder: URL!
    private var a: Store!
    private var b: Store!
    private let day = DayRange(from: "2026-12-08", to: "2026-12-08")
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-tests-\(UUID().uuidString)")
        folder = directory.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        a = try Store(url: directory.appendingPathComponent("a/a.sqlite"))
        b = try Store(url: directory.appendingPathComponent("b/b.sqlite"))
        try save(a, hour: 9, mode: "prose", chars: 1000)
        try save(a, hour: 10, mode: "coding", chars: 500)
        try save(b, hour: 14, mode: "prose", chars: 300)
        try a.updateSyncState { $0.folder = self.folder.path; $0.label = "MacBook" }
        try b.updateSyncState { $0.folder = self.folder.path; $0.label = "Studio" }
    }

    override func tearDownWithError() throws {
        a = nil
        b = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func save(_ store: Store, day: String = "2026-12-08", hour: Int, mode: String, chars: Int) throws {
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = Double(chars) / 5
        t.chars = chars
        t.cleanChars = chars - 50
        t.cleanWords = chars / 6
        t.words = chars / 5
        d.hourly[HourKey(day: day, hour: hour, modeID: mode)] = t
        // Per-key and per-pair data must never reach the folder.
        d.bigrams[BigramKey(day: day, bigram: "zq")] = BigramStat(count: 9, errors: 3)
        d.keys[KeyStatKey(day: day, modeID: mode, keyCode: 0, char: "a")] = KeyStat(presses: 9)
        try store.save(d)
    }

    private func file(of store: Store) throws -> URL {
        folder.appendingPathComponent(SyncFile.fileName(machine: try store.syncState().machineID))
    }

    private func chars(_ store: Store) throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try store.syncedTotalsByMode(in: day).map { ($0.label, $0.byMode.values.reduce(0) { $0 + $1.chars }) })
    }

    func testEachMacHasAStableRandomID() throws {
        let first = try a.syncState().machineID
        XCTAssertTrue(SyncFile.isMachineID(first))
        XCTAssertEqual(try a.syncState().machineID, first)
        XCTAssertNotEqual(try b.syncState().machineID, first)
        // The id survives every update, even one that tries to change it.
        try a.updateSyncState { $0.machineID = "something-else" }
        XCTAssertEqual(try a.syncState().machineID, first)
    }

    func testEachMacSeesTheOthersTotals() throws {
        let first = try FolderSync(store: a).run(now: now)
        XCTAssertEqual(first.written, 2)
        XCTAssertEqual(first.read, [])
        let second = try FolderSync(store: b).run(now: now)
        XCTAssertEqual(second.read.map(\.label), ["MacBook"])
        XCTAssertEqual(second.read.first?.rows, 2)
        let third = try FolderSync(store: a).run(now: now)
        XCTAssertEqual(third.read.map(\.label), ["Studio"])
        XCTAssertEqual(third.refused, [])

        XCTAssertEqual(try chars(a), ["Studio": 300])
        XCTAssertEqual(try chars(b), ["MacBook": 1500])
        XCTAssertEqual(try b.syncedTotalsByMode(in: day).first?.byMode.keys.sorted(), ["coding", "prose"])
        XCTAssertEqual(try a.syncedMachines().map(\.label), ["Studio"])
        // A Mac's own totals are untouched by what it read.
        XCTAssertEqual(try a.totals(in: day).chars, 1500)
        XCTAssertEqual(try a.syncState().lastSuccess, now)

        // Syncing again replaces, never adds; new typing on B arrives on A.
        try save(b, hour: 15, mode: "chat", chars: 200)
        try FolderSync(store: b).run(now: now)
        try FolderSync(store: a).run(now: now)
        try FolderSync(store: a).run(now: now)
        XCTAssertEqual(try chars(a), ["Studio": 500])

        // Files are private to the user and hold no key or pair data.
        let permissions = try FileManager.default.attributesOfItem(atPath: try file(of: a).path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        let text = String(decoding: try Data(contentsOf: try file(of: a)), as: UTF8.self)
        XCTAssertFalse(text.contains("zq"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2, "no temporary file is left behind")
    }

    func testATamperedFileIsRefusedAndTheLastGoodRowsAreKept() throws {
        try FolderSync(store: b).run(now: now)
        try FolderSync(store: a).run(now: now)
        XCTAssertEqual(try chars(a), ["Studio": 300])

        let url = try file(of: b)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try Data(contentsOf: url)) as? [String: Any])
        var rows = try XCTUnwrap(object["rows"] as? [[Any]])
        rows[0][4] = 999_999_999
        object["rows"] = rows
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        let result = try FolderSync(store: a).run(now: now)
        XCTAssertEqual(result.read, [])
        XCTAssertEqual(result.refused.count, 1)
        XCTAssertTrue(result.refused[0].hasPrefix(url.lastPathComponent), result.refused[0])
        XCTAssertEqual(try chars(a), ["Studio": 300], "the forged number is not taken in")
        XCTAssertEqual(try a.syncState().lastRefused, result.refused)
    }

    func testFilesThatAreNotWhatTheirNameSaysAreRefused() throws {
        try FolderSync(store: b).run(now: now)
        let good = try Data(contentsOf: try file(of: b))
        // B's file under another Mac's name, a link, junk, and a name without an id.
        try good.write(to: folder.appendingPathComponent("keystat-00000000-0000-4000-8000-000000000001.json"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("keystat-00000000-0000-4000-8000-000000000002.json"), withDestinationURL: try file(of: b))
        try Data("[1,2".utf8).write(to: folder.appendingPathComponent("keystat-00000000-0000-4000-8000-000000000003.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("keystat-evil.json"))
        try Data("hello".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        let result = try FolderSync(store: a).run(now: now)
        XCTAssertEqual(result.read.map(\.label), ["Studio"])
        XCTAssertEqual(result.refused.count, 4, "\(result.refused)")
        XCTAssertEqual(try a.syncedMachines().count, 1)
        XCTAssertEqual(try chars(a), ["Studio": 300])
    }

    func testAMacWhoseFileIsGoneIsForgotten() throws {
        try FolderSync(store: b).run(now: now)
        try FolderSync(store: a).run(now: now)
        try FileManager.default.removeItem(at: try file(of: b))
        try FolderSync(store: a).run(now: now)
        XCTAssertEqual(try a.syncedMachines(), [])
    }

    func testOffStopsReadingAndDeletesWhatWasRead() throws {
        try FolderSync(store: b).run(now: now)
        try FolderSync(store: a).run(now: now)
        XCTAssertEqual(try a.inventory().first { $0.table == "synced_hourly" }?.rows, 1)

        let left = try FolderSync(store: a).turnOff()
        XCTAssertEqual(left, try file(of: a).path, "this Mac's own file stays, and the caller is told where")
        XCTAssertEqual(try a.inventory().first { $0.table == "synced_hourly" }?.rows, 0)
        XCTAssertNil(try a.syncState().folder)
        XCTAssertThrowsError(try FolderSync(store: a).run(now: now)) { XCTAssertEqual($0 as? FolderSync.Failure, .off) }
        XCTAssertNil(try FolderSync(store: a).runIfDue(now: now))
        XCTAssertEqual(try a.syncedMachines(), [], "nothing is read while off")
        XCTAssertEqual(try a.totals(in: day).chars, 1500, "this Mac's own data is untouched")
    }

    func testRunIfDueWaitsFifteenMinutes() throws {
        XCTAssertNotNil(try FolderSync(store: a).runIfDue(now: now))
        XCTAssertNil(try FolderSync(store: a).runIfDue(now: now.addingTimeInterval(14 * 60)))
        XCTAssertNotNil(try FolderSync(store: a).runIfDue(now: now.addingTimeInterval(15 * 60)))
    }

    func testAMissingFolderIsAnErrorThatIsRemembered() throws {
        try a.updateSyncState { $0.folder = self.directory.appendingPathComponent("gone").path }
        XCTAssertThrowsError(try FolderSync(store: a).run(now: now))
        let state = try a.syncState()
        XCTAssertNotNil(state.lastError)
        XCTAssertEqual(state.lastAttempt, now)
        XCTAssertNil(state.lastSuccess)
        // A failed try still counts as a try, so the agent does not retry every minute.
        XCTAssertNil(try FolderSync(store: a).runIfDue(now: now.addingTimeInterval(60)))
    }

    func testDeleteAllDataRemovesSyncedRowsToo() throws {
        try FolderSync(store: b).run(now: now)
        try FolderSync(store: a).run(now: now)
        try a.deleteAllData()
        XCTAssertEqual(try a.syncedMachines(), [])
    }
}
