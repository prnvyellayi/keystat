import XCTest
@testable import KeystatCore

final class SyncFileTests: XCTestCase {
    private let machine = "11111111-2222-4333-8444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_797_000_000)   // December 2026

    private func totals() -> Totals {
        var t = Totals()
        t.activeSeconds = 612.25
        t.chars = 3000
        t.deleted = 150
        t.words = 600
        t.cleanWords = 520
        t.cleanChars = 2500
        t.navKeys = 12
        t.shortcutKeys = 7
        t.navSeconds = 3.5
        t.correctionSeconds = 41
        t.ikiCount = 2990
        t.ikiSum = 612.25
        t.ikiSumSq = 190.5
        t.sessionSeconds = 1800
        t.lines = 14
        return t
    }

    private func file() -> SyncFile {
        SyncFile(machine: machine, label: "MacBook", written: Date(timeIntervalSince1970: 1_796_999_000), rows: [
            (HourKey(day: "2026-12-08", hour: 10, modeID: "prose"), totals()),
            (HourKey(day: "2026-12-08", hour: 10, modeID: "my-mode-2"), Totals()),
        ])
    }

    /// The good file as a JSON object, for changing one thing at a time.
    private func object() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try file().encoded()) as? [String: Any])
    }

    private func parse(_ object: [String: Any], machine: String? = nil) throws -> SyncFile {
        try SyncFile.parse(try JSONSerialization.data(withJSONObject: object), expectedMachine: machine ?? self.machine, now: now)
    }

    private func withRow(_ change: (inout [Any]) -> Void) throws -> [String: Any] {
        var object = try object()
        var rows = try XCTUnwrap(object["rows"] as? [[Any]])
        change(&rows[0])
        object["rows"] = rows
        return object
    }

    func testRoundTrip() throws {
        let parsed = try SyncFile.parse(try file().encoded(), expectedMachine: machine, now: now)
        XCTAssertEqual(parsed, file())
        XCTAssertEqual(parsed.rows[0].totals, totals())
    }

    func testFileNames() {
        XCTAssertEqual(SyncFile.fileName(machine: machine), "keystat-\(machine).json")
        XCTAssertEqual(SyncFile.machine(fromFileName: "keystat-\(machine).json"), machine)
        for name in ["keystat-evil.json", "keystat-.json", "keystat-ABCDEF12-2222-4333-8444-555555555555.json", "other-\(machine).json",
                     "keystat-\(machine).json.icloud", "keystat-../../etc/passwd.json"] {
            XCTAssertNil(SyncFile.machine(fromFileName: name), name)
        }
        XCTAssertTrue(SyncFile.isMachineID(SyncFile.newMachineID()))
    }

    func testLabels() {
        XCTAssertEqual(SyncFile.cleanLabel("  Studio  "), "Studio")
        XCTAssertNil(SyncFile.cleanLabel(""))
        XCTAssertNil(SyncFile.cleanLabel("   "))
        XCTAssertNil(SyncFile.cleanLabel(String(repeating: "x", count: 41)))
        XCTAssertNil(SyncFile.cleanLabel("two\nlines"))
        XCTAssertNil(SyncFile.cleanLabel("bell\u{07}"))
    }

    func testHeaderIsChecked() throws {
        func refusal(_ change: (inout [String: Any]) -> Void, machine: String? = nil) throws -> SyncFile.Refusal? {
            var object = try object()
            change(&object)
            do { _ = try parse(object, machine: machine); return nil } catch let refusal as SyncFile.Refusal { return refusal }
        }
        XCTAssertEqual(try refusal { $0["schema"] = 2 }, .wrongSchema)
        XCTAssertEqual(try refusal { $0["schema"] = true }, .wrongSchema)
        XCTAssertEqual(try refusal { $0["machine"] = "not-a-uuid" }, .badMachine)
        XCTAssertEqual(try refusal { $0["machine"] = 7 }, .badMachine)
        XCTAssertEqual(try refusal({ _ in }, machine: "99999999-2222-4333-8444-555555555555"), .machineMismatch)
        XCTAssertEqual(try refusal { $0["label"] = "" }, .badLabel)
        XCTAssertEqual(try refusal { $0["label"] = " padded " }, .badLabel)
        XCTAssertEqual(try refusal { $0["label"] = String(repeating: "x", count: 500) }, .badLabel)
        XCTAssertEqual(try refusal { $0["label"] = "a\nb" }, .badLabel)
        XCTAssertEqual(try refusal { $0["extra"] = "typed text could hide here" }, .badHeader)
        XCTAssertEqual(try refusal { $0["rows"] = "none" }, .badHeader)
        XCTAssertEqual(try refusal { $0.removeValue(forKey: "written") }, .badHeader)
        XCTAssertEqual(try refusal { $0["written"] = 12 }, .badHeader)                       // before the app existed
        XCTAssertEqual(try refusal { $0["written"] = 1_797_000_000 + 10 * 86_400 }, .badHeader)   // the future
        XCTAssertNil(try refusal { _ in })
    }

    func testNotJSONAndTooLarge() {
        for text in ["", "[1,2", "[]", "\"keystat\"", "null"] {
            XCTAssertThrowsError(try SyncFile.parse(Data(text.utf8), expectedMachine: machine, now: now), text) {
                XCTAssertEqual($0 as? SyncFile.Refusal, .notJSON)
            }
        }
        let huge = Data(count: SyncFile.maximumBytes + 1)
        XCTAssertThrowsError(try SyncFile.parse(huge, expectedMachine: machine, now: now)) {
            XCTAssertEqual($0 as? SyncFile.Refusal, .tooLarge)
        }
    }

    func testEveryRowFieldIsChecked() throws {
        let bad: [(String, (inout [Any]) -> Void)] = [
            ("a 19th field", { $0.append(1) }),
            ("a field short", { $0.removeLast() }),
            ("day not a day", { $0[0] = "2026-02-31" }),
            ("day with text", { $0[0] = "hello world" }),
            ("day in the future", { $0[0] = "2027-06-01" }),
            ("day before the app", { $0[0] = "1999-01-01" }),
            ("day as a number", { $0[0] = 20261208 }),
            ("hour 24", { $0[1] = 24 }),
            ("hour negative", { $0[1] = -1 }),
            ("hour and a half", { $0[1] = 10.5 }),
            ("hour as text", { $0[1] = "10" }),
            ("mode with a space", { $0[2] = "my mode" }),
            ("mode in capitals", { $0[2] = "Prose" }),
            ("mode empty", { $0[2] = "" }),
            ("mode too long", { $0[2] = String(repeating: "a", count: 41) }),
            ("mode as a number", { $0[2] = 3 }),
            ("active time over an hour", { $0[3] = 9000.0 }),
            ("negative active time", { $0[3] = -1.0 }),
            ("active time as text", { $0[3] = "600" }),
            ("huge count", { $0[4] = 1_000_000_000 }),
            ("negative count", { $0[5] = -3 }),
            ("fractional count", { $0[6] = 1.5 }),
            ("boolean count", { $0[7] = true }),
            ("null count", { $0[8] = NSNull() }),
            ("text count", { $0[9] = "12" }),
            ("nested value", { $0[10] = [1, 2] }),
            ("session over an hour", { $0[16] = 86_400.0 }),
            ("negative lines", { $0[17] = -1 }),
        ]
        for (name, change) in bad {
            XCTAssertThrowsError(try parse(try withRow(change)), name) {
                XCTAssertEqual($0 as? SyncFile.Refusal, .badRow(0), name)
            }
        }
    }

    func testOneBadRowRefusesTheWholeFile() throws {
        var object = try object()
        var rows = try XCTUnwrap(object["rows"] as? [[Any]])
        rows[1][4] = -1
        object["rows"] = rows
        XCTAssertThrowsError(try parse(object)) { XCTAssertEqual($0 as? SyncFile.Refusal, .badRow(1)) }

        rows[1] = rows[0]
        object["rows"] = rows
        XCTAssertThrowsError(try parse(object)) { XCTAssertEqual($0 as? SyncFile.Refusal, .duplicateRow(1)) }

        object["rows"] = ["not a row"]
        XCTAssertThrowsError(try parse(object)) { XCTAssertEqual($0 as? SyncFile.Refusal, .badRow(0)) }
    }

    func testAnHonestRowAtTheLimitsIsAccepted() throws {
        // A word begun in one hour and finished in the next leaves more clean characters than
        // characters in the second hour's row; a session gap is filed under the hour that ends it.
        let object = try withRow {
            $0[4] = 2
            $0[8] = 9
            $0[16] = 3890.0
        }
        XCTAssertNoThrow(try parse(object))
    }
}
