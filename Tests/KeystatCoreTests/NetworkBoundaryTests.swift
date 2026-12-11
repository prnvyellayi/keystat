import XCTest

/// Network code may live in one target only, `keystat-sync`. This reads the sources of every
/// other target and fails if any of them mentions a networking API.
final class NetworkBoundaryTests: XCTestCase {
    private static let forbidden = ["URLSession", "import Network", "CFNetwork", "NWConnection"]
    private static let networkTarget = "keystat-sync"

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
    }

    private func swiftFiles(in directory: URL) throws -> [URL] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    func testOnlyTheSyncTargetHasNetworkCode() throws {
        let targets = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath }
        XCTAssertTrue(targets.contains { $0.lastPathComponent == Self.networkTarget }, "the sync target has moved; update this test")
        var scanned = 0
        for target in targets where target.lastPathComponent != Self.networkTarget {
            for file in try swiftFiles(in: target) {
                let text = try String(contentsOf: file, encoding: .utf8)
                scanned += 1
                for word in Self.forbidden where text.contains(word) {
                    XCTFail("\(target.lastPathComponent)/\(file.lastPathComponent) mentions \(word): network code belongs in \(Self.networkTarget) only")
                }
            }
        }
        // Every other target was really read: the agent, the CLI, the UI and the three libraries.
        XCTAssertGreaterThan(scanned, 25)
        XCTAssertGreaterThanOrEqual(targets.count, 7)
    }

    /// The check itself works: the sync target does trip it.
    func testTheSyncTargetIsWhereTheNetworkCodeIs() throws {
        let text = try swiftFiles(in: sources.appendingPathComponent(Self.networkTarget))
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("URLSession"))
    }

    /// No other target can link the sync target's code: it is an executable, and the manifest
    /// gives it no library to share.
    func testNoTargetDependsOnTheSyncTarget() throws {
        let manifest = try String(contentsOf: sources.deletingLastPathComponent().appendingPathComponent("Package.swift"), encoding: .utf8)
        for line in manifest.split(separator: "\n") where line.contains("dependencies:") {
            XCTAssertFalse(line.contains("dependencies: [") && line.split(separator: "[").last?.contains(Self.networkTarget) == true, String(line))
        }
    }
}
