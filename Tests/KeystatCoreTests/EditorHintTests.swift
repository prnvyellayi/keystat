import XCTest
@testable import KeystatCore

final class EditorHintTests: XCTestCase {
    private let writer = "11111111-2222-3333-4444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_796_800_000)
    private let nowMs = 1_796_800_000_000

    private func file(_ changes: [String: Any] = [:], remove: [String] = []) -> Data {
        var object: [String: Any] = [
            "v": 1, "w": writer, "editor": "cursor", "ts": nowMs - 2000, "focused": true,
            "lang": "python", "lastTyped": nowMs - 3000,
        ]
        for (key, value) in changes { object[key] = value }
        for key in remove { object.removeValue(forKey: key) }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Parsing

    func testAValidFileParses() {
        let hint = EditorHint.parse(file(), now: now)
        XCTAssertEqual(hint, EditorHint(
            writer: writer, editor: "cursor", time: now.addingTimeInterval(-2), focused: true,
            language: "python", lastTyped: now.addingTimeInterval(-3)
        ))
    }

    func testTheExtensionsOwnOutputParses() {
        // Byte for byte what JSON.stringify writes in the extension.
        let text = #"{"v":1,"w":"11111111-2222-3333-4444-555555555555","editor":"vscode","ts":1796799999000,"focused":false,"lang":null,"lastTyped":0}"#
        let hint = EditorHint.parse(Data(text.utf8), now: now)
        XCTAssertEqual(hint?.editor, "vscode")
        XCTAssertEqual(hint?.focused, false)
        XCTAssertNil(hint?.language)
        XCTAssertNil(hint?.lastTyped)
    }

    func testNoLanguageAndNoTypingAreAllowed() {
        let hint = EditorHint.parse(file(["lang": NSNull(), "lastTyped": 0]), now: now)
        XCTAssertNotNil(hint)
        XCTAssertNil(hint?.language)
        XCTAssertNil(hint?.lastTyped)
    }

    func testLanguageIsLowercasedAndUnknownKeysAreIgnored() {
        XCTAssertEqual(EditorHint.parse(file(["lang": "Dockerfile"]), now: now)?.language, "dockerfile")
        XCTAssertNotNil(EditorHint.parse(file(["path": "/Users/me/secret.py"]), now: now), "extra keys are dropped, not stored")
    }

    func testAnythingMalformedIsRefused() {
        let padded = file(["padding": String(repeating: "x", count: EditorHint.maximumBytes)])
        let bad: [(String, Data)] = [
            ("empty", Data()),
            ("not JSON", Data("focused=true".utf8)),
            ("an array", Data("[1,2,3]".utf8)),
            ("wrong version", file(["v": 2])),
            ("version as a string", file(["v": "1"])),
            ("writer is not a UUID", file(["w": "../../etc/passwd"])),
            ("uppercase writer", file(["w": "ABCDEF11-2222-3333-4444-555555555555"])),
            ("editor that is not a short word", file(["editor": "Cursor 3"])),
            ("overlong editor", file(["editor": String(repeating: "a", count: 17)])),
            ("missing editor", file(remove: ["editor"])),
            ("focused as a number", file(["focused": 1])),
            ("focused as a string", file(["focused": "true"])),
            ("missing focused", file(remove: ["focused"])),
            ("language key missing", file(remove: ["lang"])),
            ("language as a number", file(["lang": 7])),
            ("empty language", file(["lang": ""])),
            ("language with a path in it", file(["lang": "py/../../x"])),
            ("language with a space", file(["lang": "plain text"])),
            ("non-ASCII language", file(["lang": "pythön"])),
            ("overlong language", file(["lang": String(repeating: "a", count: 41)])),
            ("fractional time", file(["ts": 1_796_799_998_000.5])),
            ("time as a boolean", file(["ts": true])),
            ("time as a string", file(["ts": "1796799998000"])),
            ("missing time", file(remove: ["ts"])),
            ("from before the app existed", file(["ts": 1_000_000_000_000, "lastTyped": 0])),
            ("from the future", file(["ts": nowMs + 60_000])),
            ("typing time missing", file(remove: ["lastTyped"])),
            ("typing time as a boolean", file(["lastTyped": false])),
            ("negative typing time", file(["lastTyped": -5])),
            ("typing from before the app existed", file(["lastTyped": 1_000_000_000_000])),
            ("typing later than the file that reports it", file(["lastTyped": nowMs])),
            ("too large", padded),
        ]
        for (reason, data) in bad {
            XCTAssertNil(EditorHint.parse(data, now: now), reason)
        }
    }

    func testTheSizeCapIsExact() {
        // Padding that brings the file to exactly the cap is accepted; one byte more is not.
        let base = file(["p": ""]).count
        let atCap = file(["p": String(repeating: "x", count: EditorHint.maximumBytes - base)])
        XCTAssertEqual(atCap.count, EditorHint.maximumBytes)
        XCTAssertNotNil(EditorHint.parse(atCap, now: now))
        XCTAssertNil(EditorHint.parse(file(["p": String(repeating: "x", count: EditorHint.maximumBytes - base + 1)]), now: now))
    }

    // MARK: - Languages

    func testProseLanguagesAreNotCode() {
        for language in ["markdown", "mdx", "plaintext", "latex", "restructuredtext", "asciidoc", "git-commit", "git-rebase", "scminput", "log"] {
            XCTAssertFalse(EditorHint.isCodeLanguage(language), language)
        }
        XCTAssertFalse(EditorHint.isCodeLanguage("Markdown"))
        for language in ["python", "swift", "typescript", "json", "yaml", "shellscript", "dockerfile", "other", "c++", "tex"] {
            XCTAssertTrue(EditorHint.isCodeLanguage(language), language)
        }
    }

    // MARK: - Verdict

    /// A burst that ran from 10 s to 4 s before `now`.
    private var start: Date { now.addingTimeInterval(-10) }
    private var end: Date { now.addingTimeInterval(-4) }

    private func hint(age: TimeInterval = 1, focused: Bool = true, language: String? = "python", typedBeforeNow: TimeInterval? = 4) -> EditorHint {
        EditorHint(
            writer: writer, editor: "cursor", time: now.addingTimeInterval(-age), focused: focused,
            language: language, lastTyped: typedBeforeNow.map { now.addingTimeInterval(-$0) }
        )
    }

    private func verdict(_ hint: EditorHint) -> TypingKind? {
        hint.verdict(burstStart: start, burstEnd: end, now: now)
    }

    func testTypingThatLandedInACodeDocumentIsCode() {
        XCTAssertEqual(verdict(hint()), .code)
        XCTAssertEqual(verdict(hint(language: "other")), .code)
    }

    func testTypingThatLandedInAProseDocumentIsProse() {
        XCTAssertEqual(verdict(hint(language: "markdown")), .prose)
        XCTAssertEqual(verdict(hint(language: "git-commit")), .prose)
    }

    func testTypingThatDidNotLandInTheDocumentIsProse() {
        XCTAssertEqual(verdict(hint(typedBeforeNow: 60)), .prose, "the document was last typed in long before the burst")
        XCTAssertEqual(verdict(hint(typedBeforeNow: nil)), .prose, "the document was never typed in")
        XCTAssertEqual(verdict(hint(language: nil, typedBeforeNow: nil)), .prose, "no document in front at all")
    }

    func testTheWindowAroundTheBurstIsOneSecondBeforeAndTwoAfter() {
        // The burst is 10 s to 4 s before now, so the window is 11 s to 2 s before now.
        XCTAssertEqual(verdict(hint(typedBeforeNow: 11)), .code)
        XCTAssertEqual(verdict(hint(typedBeforeNow: 11.01)), .prose)
        XCTAssertEqual(verdict(hint(typedBeforeNow: 2)), .code)
        XCTAssertEqual(verdict(hint(typedBeforeNow: 1.99)), .prose)
    }

    func testAStaleHintVouchesForNothing() {
        XCTAssertEqual(verdict(hint(age: 12)), .code)
        XCTAssertNil(verdict(hint(age: 12.01)))
        XCTAssertNil(verdict(hint(age: 3600, typedBeforeNow: nil)))
    }

    func testAnEditorJustSwitchedAwayFromStillSaysWhereTheTypingLanded() {
        // Written 1 s ago, after the burst's last key 4 s ago: the blur that ended the burst.
        XCTAssertEqual(verdict(hint(focused: false)), .code)
        XCTAssertEqual(verdict(hint(focused: false, language: "markdown")), .prose)
    }

    func testAnUnfocusedEditorCannotSayTypingLandedNowhere() {
        XCTAssertNil(verdict(hint(focused: false, language: nil, typedBeforeNow: nil)))
        XCTAssertNil(verdict(hint(focused: false, typedBeforeNow: 60)), "typed in this window long before the burst")
    }

    func testAnUnfocusedReportWrittenBeforeTheBurstEndedVouchesForNothing() {
        // Blurred 6 s ago, while the burst went on until 4 s ago: the typing was somewhere else.
        XCTAssertNil(verdict(hint(age: 6, focused: false, typedBeforeNow: 7)))
    }

    func testAHintFromTheFutureVouchesForNothing() {
        XCTAssertNotNil(verdict(hint(age: -EditorHint.clockSlack)))
        XCTAssertNil(verdict(hint(age: -EditorHint.clockSlack - 0.01)))
    }
}
