import XCTest
import KeystatCore
@testable import KeystatStore

final class BoardsFilesTests: XCTestCase {
    private var directory: URL!
    private var files: BoardsFiles!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keystat-boards-tests-\(UUID().uuidString)")
        files = BoardsFiles(databaseURL: directory.appendingPathComponent("test.sqlite"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func permissions(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    func testFilesLiveBesideTheDatabase() {
        XCTAssertEqual(files.credentialsURL.path, directory.appendingPathComponent("boards.json").path)
        XCTAssertEqual(files.cacheURL.path, directory.appendingPathComponent("boards-cache.json").path)
    }

    func testNoCredentialsUntilSaved() throws {
        XCTAssertNil(try files.loadCredentials())
        XCTAssertNil(files.loadCache())
    }

    func testCredentialsRoundTripAndAreOwnerOnly() throws {
        let credentials = BoardsCredentials(server: "http://localhost:8787", handle: "ada", installID: "abc", secret: "s3cret")
        try files.save(credentials)
        XCTAssertEqual(try files.loadCredentials(), credentials)
        XCTAssertEqual(try permissions(files.credentialsURL), 0o600)
        // Saving over a file someone made readable puts the permission back.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files.credentialsURL.path)
        try files.save(credentials)
        XCTAssertEqual(try permissions(files.credentialsURL), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["boards.json"], "no temporary file is left")
    }

    func testCredentialsAreNotInTheDatabase() throws {
        let store = try Store(url: directory.appendingPathComponent("test.sqlite"))
        try files.save(BoardsCredentials(server: "http://localhost:8787", handle: "ada", installID: "abc", secret: "s3cret-value"))
        _ = try store.loadSettings()
        for suffix in ["", "-wal"] {
            guard let data = FileManager.default.contents(atPath: store.url.path + suffix) else { continue }
            XCTAssertNil(data.range(of: Data("s3cret-value".utf8)))
        }
    }

    func testCacheRoundTripIsCleanedAndOwnerOnly() throws {
        let you = BoardsCache.You(handle: "ada", value: 62, activeMinutes: 140, hidden: false, ranked: true, rank: 1, reason: nil)
        let rows = [
            BoardsCache.Row(rank: 1, handle: "ada", value: 62, activeMinutes: 140),
            BoardsCache.Row(rank: 2, handle: "not a handle", value: 50, activeMinutes: 130),
        ]
        let cache = BoardsCache(
            fetchedAt: Date(timeIntervalSince1970: 1_796_904_000), handle: "ada", hidden: false, week: "2026-W50",
            boards: [BoardsCache.Board(code: "global", name: "Global", views: [
                BoardsCache.View(week: "2026-W50", mode: "all", metric: "speed", rows: rows, you: you),
            ])]
        )
        try files.save(cache)
        XCTAssertEqual(try permissions(files.cacheURL), 0o600)
        let loaded = try XCTUnwrap(files.loadCache())
        XCTAssertEqual(loaded, cache.sanitized())
        XCTAssertEqual(loaded.boards[0].views[0].rows.map(\.handle), ["ada"])
        XCTAssertEqual(loaded.fetchedAt, cache.fetchedAt)
    }

    func testCacheWrittenByHandIsCleanedOnRead() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = #"""
        {"fetched_at":1796904000,"handle":"ada","hidden":false,"week":"2026-W50","boards":[
          {"code":"global","name":"Glo\u0007bal","views":[{"week":"2026-W50","mode":"all","metric":"speed",
            "rows":[{"rank":1,"handle":"bad handle!","value":99,"active_minutes":200}],
            "you":{"handle":"x","value":62,"active_minutes":140,"hidden":false,"ranked":true,"rank":1,"reason":null}}]}]}
        """#
        try Data(text.utf8).write(to: files.cacheURL)
        let loaded = try XCTUnwrap(files.loadCache())
        XCTAssertEqual(loaded.boards[0].name, "Global")
        XCTAssertEqual(loaded.boards[0].views[0].rows, [])
        XCTAssertEqual(loaded.boards[0].views[0].you.handle, "ada")
    }

    func testUnreadableCacheIsNoCache() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: files.cacheURL)
        XCTAssertNil(files.loadCache())
    }

    func testRemoveAllLeavesNothing() throws {
        try files.save(BoardsCredentials(server: "http://localhost:8787"))
        try files.removeAll()
        XCTAssertNil(try files.loadCredentials())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        try files.removeAll()
    }
}
