import Foundation
import KeystatCore

/// The two leaderboard files kept beside the database: `boards.json` (where the service is and
/// this install's secret) and `boards-cache.json` (the rankings last fetched).
public struct BoardsFiles {
    public let directory: URL

    /// The folder holding the database is Keystat's data folder, wherever `KEYSTAT_DB` points it.
    public init(databaseURL: URL = Store.defaultURL) {
        directory = databaseURL.deletingLastPathComponent()
    }

    public var credentialsURL: URL { directory.appendingPathComponent("boards.json") }
    public var cacheURL: URL { directory.appendingPathComponent("boards-cache.json") }

    /// Nil when the person never set leaderboards up.
    public func loadCredentials() throws -> BoardsCredentials? {
        guard FileManager.default.fileExists(atPath: credentialsURL.path) else { return nil }
        return try JSONDecoder().decode(BoardsCredentials.self, from: Data(contentsOf: credentialsURL))
    }

    public func save(_ credentials: BoardsCredentials) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(try encoder.encode(credentials), to: credentialsURL)
    }

    /// The rankings last fetched, cleaned of anything unexpected, or nil when there are none or
    /// the file cannot be read.
    public func loadCache() -> BoardsCache? {
        guard let data = try? Data(contentsOf: cacheURL), data.count <= 8 * 1024 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(BoardsCache.self, from: data))?.sanitized()
    }

    public func save(_ cache: BoardsCache) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try write(try encoder.encode(cache.sanitized()), to: cacheURL)
    }

    public func removeCache() throws {
        if FileManager.default.fileExists(atPath: cacheURL.path) { try FileManager.default.removeItem(at: cacheURL) }
    }

    /// Removes both files: what `delete-me` leaves behind on this Mac is nothing.
    public func removeAll() throws {
        try removeCache()
        if FileManager.default.fileExists(atPath: credentialsURL.path) { try FileManager.default.removeItem(at: credentialsURL) }
    }

    /// Writes a file readable by the owner only. It is created with that permission and then
    /// moved into place, so the secret is never on disk under a wider one.
    private func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? manager.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

/// Runs `keystat-sync`, the one program in Keystat that talks to a network. The agent, the
/// dashboard and the CLI reach the leaderboard service only by starting it.
public enum SyncTool {
    public static let name = "keystat-sync"

    /// `keystat-sync` beside the running program, or nil when it is not there.
    public static var url: URL? {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let tool = executable.deletingLastPathComponent().appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    /// Runs it against the given database and waits. With `capture` its output is returned;
    /// without, it goes to this program's own output. Blocks: not for the main thread of an app.
    public static func run(_ arguments: [String], databaseURL: URL, capture: Bool) -> (status: Int32, output: String) {
        guard let url else { return (-1, "\(name) is not installed beside \(Bundle.main.executableURL?.lastPathComponent ?? "this program").") }
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["KEYSTAT_DB"] = databaseURL.path
        process.environment = environment
        let pipe = Pipe()
        if capture {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "Could not start \(name): \(error.localizedDescription)") }
        let data = capture ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
