import Foundation
import KeystatStore

/// Keeps the leaderboards current for someone who opted in: once an hour it starts
/// `keystat-sync push` and then `keystat-sync ranks` as child processes. This process links no
/// network code and never connects to anything itself.
final class BoardsSync {
    static let interval: TimeInterval = 3600
    /// The first run waits a little, so launch is not slowed by it.
    static let firstDelay: TimeInterval = 90

    private let databaseURL: URL
    private let queue = DispatchQueue(label: "app.keystat.boards-sync", qos: .utility)
    private var timers: [Timer] = []

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func start() {
        timers = [
            Timer.scheduledTimer(withTimeInterval: Self.firstDelay, repeats: false) { [weak self] _ in self?.sync() },
            Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in self?.sync() },
        ]
    }

    /// Does nothing unless `boards.json` exists and holds a registered handle.
    private func sync() {
        let databaseURL = self.databaseURL
        queue.async {
            guard (try? BoardsFiles(databaseURL: databaseURL).loadCredentials())?.isRegistered == true else { return }
            for command in ["push", "ranks"] {
                let result = SyncTool.run([command], databaseURL: databaseURL, capture: true)
                if result.status != 0 {
                    // The tool's output holds days, counts and the server's reason, never typed text.
                    let firstLine = result.output.split(separator: "\n").first.map(String.init) ?? ""
                    NSLog("Keystat: keystat-sync %@ failed with status %d: %@", command, result.status, firstLine)
                }
            }
        }
    }
}
