import XCTest
import KeystatCore
@testable import KeystatStore

final class EditorRecordTests: XCTestCase {
    private let writer = "11111111-2222-3333-4444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_796_800_000)

    private func line(_ changes: [String: Any] = [:], remove: [String] = []) -> Substring {
        var object: [String: Any] = [
            "v": 1, "w": writer, "seq": 3, "ts": 1_796_796_960_000, "editor": "cursor", "lang": "python",
            "typed": 9, "deleted": 1, "other": 40, "undo": 1, "composed": 0,
            "errUp": 2, "errDown": 1, "warnUp": 0, "warnDown": 3,
        ]
        for (key, value) in changes { object[key] = value }
        for key in remove { object.removeValue(forKey: key) }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return Substring(String(decoding: data, as: UTF8.self))
    }

    func testAValidLineParses() {
        let record = EditorRecord.parse(line(), now: now)
        XCTAssertEqual(record?.language, "python")
        XCTAssertEqual(record?.editor, "cursor")
        XCTAssertEqual(record?.typed, 9)
        XCTAssertEqual(record?.other, 40)
        XCTAssertEqual(record?.errorsAppeared, 2)
        XCTAssertEqual(record?.warningsCleared, 3)
        XCTAssertEqual(record?.time, Date(timeIntervalSince1970: 1_796_796_960))
    }

    func testAnythingMalformedIsRefused() {
        let bad: [(String, Substring)] = [
            ("not JSON", "typed=9"),
            ("an array", "[1,2,3]"),
            ("wrong version", line(["v": 2])),
            ("writer is not a UUID", line(["w": "../../etc/passwd"])),
            ("uppercase writer", line(["w": "ABCDEF11-2222-3333-4444-555555555555"])),
            ("negative count", line(["typed": -1])),
            ("absurd count", line(["other": 5_000_000])),
            ("fractional count", line(["typed": 1.5])),
            ("boolean for a number", line(["undo": true])),
            ("string for a number", line(["typed": "9"])),
            ("missing field", line(remove: ["errUp"])),
            ("language with a path in it", line(["lang": "py/../../x"])),
            ("language with a space", line(["lang": "plain text"])),
            ("overlong language", line(["lang": String(repeating: "a", count: 41)])),
            ("editor that is not a short word", line(["editor": "Cursor 3"])),
            ("from before the app existed", line(["ts": 1_000_000_000_000])),
            ("from the future", line(["ts": 1_796_800_000_000 + 2 * 86_400_000])),
            ("overlong line", Substring(String(repeating: "x", count: 2000))),
        ]
        for (reason, text) in bad {
            XCTAssertNil(EditorRecord.parse(text, now: now), reason)
        }
    }

    func testLanguageIsLowercasedAndUnknownKeysAreIgnored() {
        XCTAssertEqual(EditorRecord.parse(line(["lang": "Dockerfile"]), now: now)?.language, "dockerfile")
        XCTAssertNotNil(EditorRecord.parse(line(["path": "/Users/me/secret.py"]), now: now), "extra keys are dropped, not stored")
    }
}

final class SpoolIngesterTests: XCTestCase {
    private var directory: URL!
    private var spool: URL!
    private let writer = "11111111-2222-3333-4444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_796_800_000)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-spool-tests-\(UUID().uuidString)")
        spool = directory.appendingPathComponent("spool")
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func record(seq: Int, lang: String = "python", typed: Int = 10, other: Int = 0, errUp: Int = 0, writer: String? = nil) -> String {
        """
        {"v":1,"w":"\(writer ?? self.writer)","seq":\(seq),"ts":1796796960000,"editor":"vscode","lang":"\(lang)","typed":\(typed),"deleted":0,"other":\(other),"undo":0,"composed":0,"errUp":\(errUp),"errDown":0,"warnUp":0,"warnDown":0}
        """
    }

    private func append(_ text: String, file: String? = nil) throws {
        let url = spool.appendingPathComponent(file ?? "\(writer).0.jsonl")
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    private func makeStore() throws -> Store {
        try Store(url: directory.appendingPathComponent("test.sqlite"))
    }

    private var day: DayRange { DayRange(from: "2026-12-01", to: "2026-12-31") }

    func testRecordsAreStoredOnceHoweverOftenIngestRuns() throws {
        let store = try makeStore()
        let ingester = SpoolIngester(store: store, directory: spool)
        try append(record(seq: 0, typed: 10, other: 40, errUp: 2) + "\n" + record(seq: 1, lang: "swift", typed: 5) + "\n")

        XCTAssertEqual(try ingester.ingest(now: now).records, 2)
        XCTAssertEqual(try ingester.ingest(now: now).records, 0)
        try append(record(seq: 2, typed: 7) + "\n")
        XCTAssertEqual(try ingester.ingest(now: now).records, 1)

        let stats = try store.editorStats(in: day)
        XCTAssertEqual(stats.map(\.language), ["python", "swift"])
        XCTAssertEqual(stats[0].typed, 17)
        XCTAssertEqual(stats[0].other, 40)
        XCTAssertEqual(stats[0].errorsAppeared, 2)
        XCTAssertEqual(stats[0].typedShare!, 17.0 / 57, accuracy: 1e-9)
        XCTAssertEqual(stats[1].typed, 5)
    }

    func testALineStillBeingWrittenWaitsForItsNewline() throws {
        let store = try makeStore()
        let ingester = SpoolIngester(store: store, directory: spool)
        let whole = record(seq: 0)
        try append(String(whole.prefix(60)))
        XCTAssertEqual(try ingester.ingest(now: now), SpoolIngester.Result())
        try append(String(whole.dropFirst(60)) + "\n")
        XCTAssertEqual(try ingester.ingest(now: now).records, 1)
        XCTAssertEqual(try store.editorStats(in: day).first?.typed, 10)
    }

    func testBadLinesAreSkippedAndGoodOnesKept() throws {
        let store = try makeStore()
        let other = "99999999-2222-3333-4444-555555555555"
        try append(record(seq: 0) + "\nnot json\n" + record(seq: 1, writer: other) + "\n" + record(seq: 2, typed: 3) + "\n")
        let result = try SpoolIngester(store: store, directory: spool).ingest(now: now)
        XCTAssertEqual(result.records, 2)
        XCTAssertEqual(result.rejected, 2, "garbage, and a record claiming another writer")
        XCTAssertEqual(try store.editorStats(in: day).first?.typed, 13)
    }

    func testOnlyOrdinaryWellNamedFilesAreRead() throws {
        let store = try makeStore()
        // A file from elsewhere, linked into the spool under a valid name.
        let outside = directory.appendingPathComponent("outside.jsonl")
        try Data((record(seq: 0) + "\n").utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: spool.appendingPathComponent("\(writer).0.jsonl"), withDestinationURL: outside)
        try append(record(seq: 0) + "\n", file: "notes.txt")
        try append(record(seq: 0) + "\n", file: "\(writer).x.jsonl")

        let result = try SpoolIngester(store: store, directory: spool).ingest(now: now)
        XCTAssertEqual(result.records, 0)
        XCTAssertEqual(result.skippedFiles, 3)
        XCTAssertTrue(try store.editorStats(in: day).isEmpty)
    }

    func testAFullyReadIdleFileIsRemovedAndAFreshOneIsKept() throws {
        let store = try makeStore()
        let ingester = SpoolIngester(store: store, directory: spool)
        try append(record(seq: 0) + "\n")
        try ingester.ingest(now: now)
        let path = spool.appendingPathComponent("\(writer).0.jsonl").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "the extension may still be writing to it")

        try ingester.ingest(now: Date().addingTimeInterval(SpoolIngester.keepIdleFilesFor + 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(try store.editorStats(in: day).first?.typed, 10, "removing the file loses nothing")
    }

    func testLiveFilesAreNotRecordsAndNotSkippedFiles() throws {
        let store = try makeStore()
        try append(record(seq: 0) + "\n")
        try append(#"{"v":1}"#, file: "\(writer).live")
        try append(#"{"v":1"#, file: "\(writer).live.tmp")

        let result = try SpoolIngester(store: store, directory: spool).ingest(now: now)
        XCTAssertEqual(result, SpoolIngester.Result(records: 1, rejected: 0, skippedFiles: 0))
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.appendingPathComponent("\(writer).live").path), "a fresh live file is left alone")
    }

    func testALiveFileIdleForADayIsRemoved() throws {
        let store = try makeStore()
        let ingester = SpoolIngester(store: store, directory: spool)
        let live = spool.appendingPathComponent("\(writer).live")
        let temporary = spool.appendingPathComponent("\(writer).live.tmp")
        try append(#"{"v":1}"#, file: live.lastPathComponent)
        try append(#"{"v":1"#, file: temporary.lastPathComponent)
        // A link planted under a live file's name is removed as a link; what it points at is not touched.
        let outside = directory.appendingPathComponent("outside.txt")
        try Data("keep".utf8).write(to: outside)
        let link = spool.appendingPathComponent("99999999-2222-3333-4444-555555555555.live")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        try ingester.ingest(now: Date().addingTimeInterval(SpoolIngester.keepIdleFilesFor - 60))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path), "not yet a day old")

        let result = try ingester.ingest(now: Date().addingTimeInterval(SpoolIngester.keepIdleFilesFor + 60))
        XCTAssertEqual(result.skippedFiles, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertThrowsError(try FileManager.default.attributesOfItem(atPath: link.path), "the link itself is gone")
        XCTAssertEqual(try String(contentsOf: outside), "keep")
    }

    func testAMissingSpoolFolderIsNotAnError() throws {
        let store = try makeStore()
        let missing = directory.appendingPathComponent("nope")
        XCTAssertEqual(try SpoolIngester(store: store, directory: missing).ingest(now: now), SpoolIngester.Result())
    }

    func testEditorDataIsListedAndDeletedWithEverythingElse() throws {
        let store = try makeStore()
        let ingester = SpoolIngester(store: store, directory: spool)
        try append(record(seq: 0) + "\n")
        try ingester.ingest(now: now)
        XCTAssertEqual(try store.inventory().first { $0.table == "editor_stats" }?.rows, 1)

        try store.deleteAllData()
        XCTAssertTrue(try store.editorStats(in: day).isEmpty)
        XCTAssertEqual(try ingester.ingest(now: now).records, 0, "deleted data does not come back from the spool")
    }
}

final class EditorHintReaderTests: XCTestCase {
    private var directory: URL!
    private var spool: URL!
    private let writer = "11111111-2222-3333-4444-555555555555"
    private let other = "99999999-2222-3333-4444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_796_800_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-hint-tests-\(UUID().uuidString)")
        spool = directory.appendingPathComponent("spool")
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func hint(writer: String? = nil, secondsAgo: Int = 2, lang: String = "python", padding: Int = 0) -> String {
        let ts = 1_796_800_000_000 - secondsAgo * 1000
        return """
        {"v":1,"w":"\(writer ?? self.writer)","editor":"cursor","ts":\(ts),"focused":true,"lang":"\(lang)","lastTyped":\(ts - 500),"pad":"\(String(repeating: "x", count: padding))"}
        """
    }

    private func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: spool.appendingPathComponent(name))
    }

    func testTheHintIsRead() throws {
        try write(hint(), to: "\(writer).live")
        let read = EditorHintReader.newest(in: spool, now: now)
        XCTAssertEqual(read?.writer, writer)
        XCTAssertEqual(read?.language, "python")
        XCTAssertEqual(read?.time, now.addingTimeInterval(-2))
        XCTAssertEqual(read?.verdict(burstStart: now.addingTimeInterval(-6), burstEnd: now.addingTimeInterval(-3), now: now), .code)
    }

    func testTheHintWrittenLastWins() throws {
        try write(hint(secondsAgo: 9, lang: "swift"), to: "\(writer).live")
        try write(hint(writer: other, secondsAgo: 1, lang: "markdown"), to: "\(other).live")
        XCTAssertEqual(EditorHintReader.newest(in: spool, now: now)?.language, "markdown")

        try write(hint(secondsAgo: 0, lang: "swift"), to: "\(writer).live")
        XCTAssertEqual(EditorHintReader.newest(in: spool, now: now)?.language, "swift")
    }

    func testNoFolderNoFilesAndSpoolRecordsGiveNothing() throws {
        XCTAssertNil(EditorHintReader.newest(in: directory.appendingPathComponent("nope"), now: now))
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now))
        try write(hint(), to: "\(writer).0.jsonl")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "only .live files are hints")
    }

    func testOnlyOrdinaryWellNamedSmallFilesAreRead() throws {
        // A valid hint from elsewhere, linked into the spool under a valid name.
        let outside = directory.appendingPathComponent("outside.live")
        try Data(hint().utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: spool.appendingPathComponent("\(writer).live"), withDestinationURL: outside)
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "a symlink is refused")
        try FileManager.default.removeItem(at: spool.appendingPathComponent("\(writer).live"))

        try write(hint(), to: "notes.live")
        try write(hint(), to: "\(writer).1.live")
        try write(hint(), to: "\(writer).live.tmp")
        try write(hint(writer: "abcdef11-2222-3333-4444-555555555555"), to: "ABCDEF11-2222-3333-4444-555555555555.live")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "misnamed files are refused")

        try write(hint(), to: "\(other).live")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "a hint must name the writer its file is named for")

        try FileManager.default.createDirectory(at: spool.appendingPathComponent("22222222-2222-3333-4444-555555555555.live"), withIntermediateDirectories: false)
        XCTAssertEqual(mkfifo(spool.appendingPathComponent("33333333-2222-3333-4444-555555555555.live").path, 0o600), 0)
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "a folder or a pipe under a hint's name is refused, without hanging")

        try write(hint(padding: 1100), to: "\(writer).live")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "over 1 KB")
        try write("", to: "\(writer).live")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "empty")
        try write("not json", to: "\(writer).live")
        XCTAssertNil(EditorHintReader.newest(in: spool, now: now), "garbage")

        try write(hint(padding: 700), to: "\(writer).live")
        XCTAssertEqual(EditorHintReader.newest(in: spool, now: now)?.writer, writer, "a good file among bad ones is still read")
    }
}
