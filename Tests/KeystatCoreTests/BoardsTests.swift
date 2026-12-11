import XCTest
@testable import KeystatCore

final class BoardsTests: XCTestCase {
    private func totals(activeSeconds: Double = 600, chars: Int = 3000, deleted: Int = 150, cleanWords: Int = 500, cleanChars: Int = 2500) -> Totals {
        var t = Totals()
        t.activeSeconds = activeSeconds
        t.chars = chars
        t.deleted = deleted
        t.words = cleanWords + 20
        t.cleanWords = cleanWords
        t.cleanChars = cleanChars
        t.ikiCount = chars - 1
        t.ikiSum = activeSeconds
        t.ikiSumSq = activeSeconds * activeSeconds / Double(chars - 1) * 1.25
        // Fields that must never leave the Mac in any form.
        t.navKeys = 77
        t.shortcutKeys = 55
        t.lines = 33
        t.sessionSeconds = 4321
        t.correctionSeconds = 99
        return t
    }

    private func burst(day: String, mode: String, seconds: Double, cleanChars: Int) -> BurstRecord {
        BurstRecord(start: Date(timeIntervalSince1970: 1_796_900_000), day: day, duration: seconds, modeID: mode,
                    // Net speed is correct words per minute: five characters to a word here.
                    chars: cleanChars + 5, deleted: 2, words: cleanChars / 5, cleanWords: cleanChars / 5, cleanChars: cleanChars)
    }

    // MARK: - Payload

    func testPayloadKeysAreExactlyTheAllowedSet() throws {
        let days = Boards.days(
            totals: [(day: "2026-12-08", modeID: "prose", totals: totals()), (day: "2026-12-08", modeID: "coding", totals: totals())],
            bursts: [burst(day: "2026-12-08", mode: "prose", seconds: 30, cleanChars: 150)],
            goal: DailyGoal(kind: .activeMinutes, target: 15), rules: ModeRules()
        )
        XCTAssertEqual(days.count, 1)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try days[0].body()) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["modes", "goal_met"])
        XCTAssertEqual(Set(object.keys), Boards.dayKeys)
        let modes = try XCTUnwrap(object["modes"] as? [String: [String: Any]])
        XCTAssertEqual(Set(modes.keys), ["prose", "coding"])
        for (_, figures) in modes {
            XCTAssertEqual(Set(figures.keys), ["net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm"])
            XCTAssertEqual(Set(figures.keys), Boards.modeKeys)
        }
        XCTAssertEqual(days[0].path, "/v1/days/2026-12-08")
    }

    func testPayloadFigures() throws {
        let days = Boards.days(
            totals: [(day: "2026-12-08", modeID: "prose", totals: totals())],
            bursts: [
                burst(day: "2026-12-08", mode: "prose", seconds: 30, cleanChars: 150),   // 60 WPM
                burst(day: "2026-12-08", mode: "prose", seconds: 30, cleanChars: 200),   // 80 WPM
                burst(day: "2026-12-08", mode: "prose", seconds: 30, cleanChars: 175),   // 70 WPM
                burst(day: "2026-12-08", mode: "prose", seconds: 2, cleanChars: 40),     // too short to count
                burst(day: "2026-12-08", mode: "coding", seconds: 30, cleanChars: 500),  // another mode
                burst(day: "2026-12-07", mode: "prose", seconds: 30, cleanChars: 500),   // another day
            ],
            goal: nil, rules: ModeRules()
        )
        let prose = try XCTUnwrap(days.first?.modes["prose"])
        XCTAssertEqual(try XCTUnwrap(prose.netWPM), 52, accuracy: 0.001, "520 words over 10 minutes")
        XCTAssertEqual(try XCTUnwrap(prose.accuracy), 0.95, accuracy: 0.0001)
        XCTAssertEqual(prose.activeMinutes, 10, accuracy: 0.001)
        XCTAssertEqual(prose.cleanWords, 500)
        XCTAssertEqual(try XCTUnwrap(prose.medianBurstWPM), 70, accuracy: 0.001)
        XCTAssertEqual(prose.burstCount, 3)
        XCTAssertEqual(try XCTUnwrap(prose.rhythm), 0.5, accuracy: 0.01)
        XCTAssertFalse(days[0].goalMet, "with no goal set, no day meets it")
    }

    func testBodyIsStableAndRounded() throws {
        let figures = BoardDay.ModeFigures(
            netWPM: 61.23456, accuracy: 0.954321, activeMinutes: 34.5678, cleanWords: 900,
            medianBurstWPM: nil, burstCount: 0, rhythm: 0.41234
        )
        let day = BoardDay(day: "2026-12-08", modes: ["prose": figures], goalMet: true)
        XCTAssertEqual(
            String(decoding: try day.body(), as: UTF8.self),
            #"{"goal_met":true,"modes":{"prose":{"accuracy":0.9543,"active_minutes":34.6,"burst_count":0,"clean_words":900,"median_burst_wpm":null,"net_wpm":61.2,"rhythm":0.412}}}"#
        )
    }

    func testCustomModesAreSentAsOtherAndTheirNamesNeverLeave() throws {
        var rules = ModeRules()
        let custom = try XCTUnwrap(rules.addCustomMode(name: "Secret Project", wordRule: .dictionary))
        let days = Boards.days(
            totals: [
                (day: "2026-12-08", modeID: custom.id, totals: totals(activeSeconds: 300, cleanWords: 100)),
                (day: "2026-12-08", modeID: "other", totals: totals(activeSeconds: 300, cleanWords: 50)),
                (day: "2026-12-08", modeID: "gone-mode", totals: totals(activeSeconds: 60, cleanWords: 1)),
            ],
            bursts: [burst(day: "2026-12-08", mode: custom.id, seconds: 30, cleanChars: 150)], goal: nil, rules: rules
        )
        XCTAssertEqual(Array(days[0].modes.keys), ["other"])
        let other = try XCTUnwrap(days[0].modes["other"])
        XCTAssertEqual(other.cleanWords, 151)
        XCTAssertEqual(other.activeMinutes, 11, accuracy: 0.001)
        XCTAssertEqual(other.burstCount, 1)
        let text = String(decoding: try days[0].body(), as: UTF8.self).lowercased()
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("gone"))
    }

    func testOnlyAllowedModesAreEverSent() {
        XCTAssertEqual(Set(Boards.modes), ["prose", "coding", "terminal", "chat", "prompting", "browser", "other"])
    }

    func testGoalMetPerDay() {
        let goal = DailyGoal(kind: .activeMinutes, target: 10)
        let days = Boards.days(
            totals: [
                (day: "2026-12-07", modeID: "prose", totals: totals(activeSeconds: 300)),
                (day: "2026-12-07", modeID: "coding", totals: totals(activeSeconds: 300)),
                (day: "2026-12-08", modeID: "prose", totals: totals(activeSeconds: 599)),
            ],
            bursts: [], goal: goal, rules: ModeRules()
        )
        XCTAssertEqual(days.map(\.day), ["2026-12-07", "2026-12-08"])
        XCTAssertEqual(days.map(\.goalMet), [true, false])
    }

    func testDaysAndModesWithNoTypingAreNotSent() {
        var navigationOnly = Totals()
        navigationOnly.navKeys = 40
        let days = Boards.days(
            totals: [
                (day: "2026-12-07", modeID: "prose", totals: navigationOnly),
                (day: "2026-12-08", modeID: "prose", totals: totals()),
                (day: "2026-12-08", modeID: "chat", totals: navigationOnly),
            ],
            bursts: [], goal: nil, rules: ModeRules()
        )
        XCTAssertEqual(days.map(\.day), ["2026-12-08"])
        XCTAssertEqual(Array(days[0].modes.keys), ["prose"])
    }

    func testAFigureWithNoMeasurementIsNull() throws {
        var t = Totals()
        t.chars = 3
        t.activeSeconds = 0.4
        let days = Boards.days(totals: [(day: "2026-12-08", modeID: "prose", totals: t)], bursts: [], goal: nil, rules: ModeRules())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try days[0].body()) as? [String: Any])
        let prose = try XCTUnwrap((object["modes"] as? [String: [String: Any]])?["prose"])
        XCTAssertTrue(prose["net_wpm"] is NSNull)
        XCTAssertTrue(prose["median_burst_wpm"] is NSNull)
        XCTAssertTrue(prose["rhythm"] is NSNull)
    }

    // MARK: - Signing

    func testSignatureMatchesTheServersForAKnownRequest() {
        // The same request signed by server/keystat_boards.py's `sign`.
        XCTAssertEqual(
            Boards.signature(secret: "s3cret", method: "PUT", path: "/v1/days/2026-12-08", timestamp: 1_796_904_000, body: Data(#"{"a":1}"#.utf8)),
            "715a297a1f73b517f66708e53996f306bb05e871753f74989c15ea01bc83f387"
        )
    }

    func testSignatureChangesWithEveryPart() {
        func sign(_ secret: String = "k", _ method: String = "GET", _ path: String = "/v1/me", _ timestamp: Int = 100, _ body: String = "") -> String {
            Boards.signature(secret: secret, method: method, path: path, timestamp: timestamp, body: Data(body.utf8))
        }
        let base = sign()
        XCTAssertEqual(base.count, 64)
        XCTAssertEqual(base, sign())
        for other in [sign("j"), sign("k", "PUT"), sign("k", "GET", "/v1/me?x=1"), sign("k", "GET", "/v1/me", 101), sign("k", "GET", "/v1/me", 100, "{}")] {
            XCTAssertNotEqual(base, other)
        }
    }

    func testSignedHeaders() {
        let now = Date(timeIntervalSince1970: 1_796_904_000.9)
        let headers = Boards.signedHeaders(installID: "abc", secret: "s3cret", method: "PUT", path: "/v1/days/2026-12-08", body: Data(#"{"a":1}"#.utf8), now: now)
        XCTAssertEqual(headers, [
            "X-Keystat-Install": "abc",
            "X-Keystat-Timestamp": "1796904000",
            "X-Keystat-Signature": "715a297a1f73b517f66708e53996f306bb05e871753f74989c15ea01bc83f387",
        ])
    }

    // MARK: - Addresses, handles, weeks

    func testServerMustBeHTTPSExceptThisMac() throws {
        XCTAssertEqual(try Boards.serverAddress("https://boards.example.org"), "https://boards.example.org")
        XCTAssertEqual(try Boards.serverAddress(" HTTPS://Boards.Example.org:8443/ "), "https://boards.example.org:8443")
        XCTAssertEqual(try Boards.serverAddress("http://localhost:8787"), "http://localhost:8787")
        XCTAssertEqual(try Boards.serverAddress("http://127.0.0.1:8787/"), "http://127.0.0.1:8787")
        let refused = [
            "http://boards.example.org", "http://localhost.example.org", "http://127.0.0.1.example.org", "http://127.0.0.2",
            "http://192.168.1.4:8787", "ftp://localhost", "localhost:8787", "boards.example.org", "", "https://",
            "https://user:pass@boards.example.org", "https://boards.example.org/api", "https://boards.example.org?x=1",
            "http://localhost@evil.example.org", "http://[::1]:8787",
        ]
        for address in refused {
            XCTAssertThrowsError(try Boards.serverAddress(address), address)
        }
    }

    func testHandlesAndCodes() {
        for handle in ["abc", "A-b_9", String(repeating: "x", count: 24)] { XCTAssertTrue(Boards.isValidHandle(handle), handle) }
        for handle in ["ab", String(repeating: "x", count: 25), "has space", "a@b.co", "émile", "new\nline", ""] {
            XCTAssertFalse(Boards.isValidHandle(handle), handle)
        }
        for code in ["global", "k7m2p9qx"] { XCTAssertTrue(Boards.isValidCode(code), code) }
        for code in ["", "a/b", "../me", "a?b", "ABC", "a b", String(repeating: "a", count: 17)] { XCTAssertFalse(Boards.isValidCode(code), code) }
    }

    func testWeekRunsMondayToSunday() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func week(_ day: String) throws -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = utc
            let date = try XCTUnwrap(DayClock(calendar: calendar).date(fromDay: day))
            return Boards.week(of: date.addingTimeInterval(12 * 3600), timeZone: utc)
        }
        XCTAssertEqual(try week("2026-12-06"), "2026-W49")   // Sunday
        XCTAssertEqual(try week("2026-12-07"), "2026-W50")   // Monday
        XCTAssertEqual(try week("2026-12-13"), "2026-W50")   // Sunday
        XCTAssertEqual(try week("2027-01-01"), "2026-W53")   // a Friday in the last week of 2026
        XCTAssertEqual(try week("2027-01-04"), "2027-W01")
    }

    // MARK: - Cache

    func testViewDecodesFromTheServersAnswer() throws {
        let answer = #"""
        {"board":{"code":"global","name":"Global"},"week":"2026-W50","mode":"all","metric":"speed",
         "notice":"Boards are for fun, not prizes.",
         "rows":[{"rank":1,"handle":"ada","value":62.0,"active_minutes":140.0}],
         "you":{"handle":"ada","value":62.0,"active_minutes":140.0,"hidden":false,"ranked":true,"rank":1,"reason":null}}
        """#
        let view = try JSONDecoder().decode(BoardsCache.View.self, from: Data(answer.utf8))
        XCTAssertEqual(view.rows, [BoardsCache.Row(rank: 1, handle: "ada", value: 62, activeMinutes: 140)])
        XCTAssertEqual(view.you.rank, 1)
        XCTAssertNil(view.you.reason)
    }

    func testCacheFromOutsideIsCleaned() {
        let you = BoardsCache.You(handle: "<script>", value: .infinity, activeMinutes: 10, hidden: false, ranked: false, rank: nil,
                                  reason: "needs\u{0007} more\nminutes\u{202E}")
        let rows = [
            BoardsCache.Row(rank: 1, handle: "ada", value: 80, activeMinutes: 130),
            BoardsCache.Row(rank: 2, handle: "evil handle\u{001B}[2J", value: 70, activeMinutes: 130),
            BoardsCache.Row(rank: 3, handle: "nan", value: .nan, activeMinutes: 130),
        ]
        let views = [
            BoardsCache.View(week: "2026-W50", mode: "all", metric: "speed", rows: rows, you: you),
            BoardsCache.View(week: "2026-W50", mode: "gaming", metric: "speed", rows: rows, you: you),
            BoardsCache.View(week: "2026-W50", mode: "all", metric: "keys", rows: rows, you: you),
        ]
        let cache = BoardsCache(
            fetchedAt: Date(timeIntervalSince1970: 0), handle: "bob", hidden: false, week: "2026-W50",
            boards: [
                BoardsCache.Board(code: "global", name: "Glo\u{0000}bal\n" + String(repeating: "x", count: 80), views: views),
                BoardsCache.Board(code: "../../etc", name: "Bad", views: views),
            ]
        ).sanitized()
        XCTAssertEqual(cache.boards.map(\.code), ["global"])
        XCTAssertEqual(cache.boards[0].name.count, 40)
        XCTAssertTrue(cache.boards[0].name.hasPrefix("Globalx"))
        XCTAssertEqual(cache.boards[0].views.count, 1)
        let view = cache.boards[0].views[0]
        XCTAssertEqual(view.rows.map(\.handle), ["ada"])
        XCTAssertEqual(view.you.handle, "bob")
        XCTAssertNil(view.you.value)
        XCTAssertEqual(view.you.reason, "needs moreminutes")
    }

    func testCredentialsAreRegisteredOnlyWithIDAndSecret() throws {
        XCTAssertFalse(BoardsCredentials(server: "https://x.example").isRegistered)
        XCTAssertFalse(BoardsCredentials(server: "https://x.example", handle: "ada", installID: "", secret: "s").isRegistered)
        let full = BoardsCredentials(server: "https://x.example", handle: "ada", installID: "i", secret: "s")
        XCTAssertTrue(full.isRegistered)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(full)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["server", "handle", "install_id", "secret"])
    }
}
