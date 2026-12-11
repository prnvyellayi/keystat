import XCTest
@testable import KeystatCore

final class ActivityWatchExportTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!   // UTC+5:30, so the offset shows
        return calendar
    }()

    private func totals(active: Double, chars: Int, deleted: Int, cleanChars: Int) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.cleanChars = cleanChars
        t.words = cleanChars / 5      // net speed is correct words per minute
        return t
    }

    func testBucketExportShape() throws {
        let rows: [(key: HourKey, totals: Totals)] = [
            (HourKey(day: "2026-12-08", hour: 10, modeID: "prose"), totals(active: 600, chars: 3000, deleted: 150, cleanChars: 2500)),
            (HourKey(day: "2026-12-08", hour: 10, modeID: "coding"), totals(active: 0.4, chars: 3, deleted: 0, cleanChars: 0)),
            (HourKey(day: "garbage", hour: 10, modeID: "prose"), totals(active: 1, chars: 1, deleted: 0, cleanChars: 0)),
            (HourKey(day: "2026-12-08", hour: 24, modeID: "prose"), totals(active: 1, chars: 1, deleted: 0, cleanChars: 0)),
        ]
        let data = try ActivityWatchExport.json(rows: rows, created: Date(timeIntervalSince1970: 1_800_000_000), calendar: calendar)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Array(root.keys), ["buckets"])
        let buckets = try XCTUnwrap(root["buckets"] as? [String: Any])
        XCTAssertEqual(Array(buckets.keys), ["keystat-typing"])
        let bucket = try XCTUnwrap(buckets["keystat-typing"] as? [String: Any])
        XCTAssertEqual(bucket["id"] as? String, "keystat-typing")
        XCTAssertEqual(bucket["type"] as? String, "app.keystat.typing")
        XCTAssertEqual(bucket["client"] as? String, "keystat")
        XCTAssertEqual(bucket["created"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertNotNil(bucket["data"] as? [String: Any])
        // The format needs the field; it must not carry this Mac's name.
        XCTAssertEqual(bucket["hostname"] as? String, "unknown")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(ProcessInfo.processInfo.hostName))

        let events = try XCTUnwrap(bucket["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 2, "rows with an unreadable day or hour are left out")
        XCTAssertEqual(Set(events[0].keys), ["timestamp", "duration", "data"])
        XCTAssertEqual(events[0]["timestamp"] as? String, "2026-12-08T04:30:00Z")   // 10:00 in UTC+5:30
        XCTAssertEqual(events[0]["duration"] as? Double, 600)
        let prose = try XCTUnwrap(events[0]["data"] as? [String: Any])
        XCTAssertEqual(Set(prose.keys), ["mode", "net_wpm", "chars", "accuracy"])
        XCTAssertEqual(prose["mode"] as? String, "prose")
        XCTAssertEqual(prose["net_wpm"] as? Double, 50)   // 500 correct words over 10 minutes
        XCTAssertEqual(prose["chars"] as? Int, 3000)
        XCTAssertEqual(prose["accuracy"] as? Double, 0.95)
        // Under a second of typing has no speed: null, not 0.
        let coding = try XCTUnwrap(events[1]["data"] as? [String: Any])
        XCTAssertTrue(coding["net_wpm"] is NSNull)
        XCTAssertEqual(events[1]["duration"] as? Double, 0.4)
    }

    func testEmptyExportIsStillABucket() throws {
        let object = ActivityWatchExport.object(rows: [], created: Date())
        let bucket = try XCTUnwrap((object["buckets"] as? [String: Any])?["keystat-typing"] as? [String: Any])
        XCTAssertEqual((bucket["events"] as? [Any])?.count, 0)
    }
}
