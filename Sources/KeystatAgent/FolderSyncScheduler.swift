import Foundation
import KeystatStore

/// Runs folder sync from the agent, off the main thread: the folder may sit on iCloud Drive or a
/// network share, where reading a file can stall, and the main thread serves the event tap.
/// Main thread only, except for the work it sends to its queue.
final class FolderSyncScheduler {
    private let queue = DispatchQueue(label: "app.keystat.folder-sync", qos: .utility)
    private var running = false
    private var lastCheck = Date.distantPast

    /// Called from the agent's housekeeping. Looks once a minute whether a sync is due; the sync
    /// itself decides from the stored state (a folder is set, and 15 minutes have passed).
    /// `onFailure` is called on the main thread with a message when a sync fails or refuses a file.
    func tick(storeURL: URL, onFailure: @escaping (String) -> Void) {
        guard !running, Date().timeIntervalSince(lastCheck) >= 60 else { return }
        lastCheck = Date()
        running = true
        queue.async { [weak self] in
            var message: String?
            do {
                // A connection of its own: a `Store` belongs to one thread.
                let result = try FolderSync(store: try Store(url: storeURL)).runIfDue()
                if let refused = result?.refused, !refused.isEmpty {
                    message = "Folder sync refused \(refused.count) file\(refused.count == 1 ? "" : "s"): \(refused.joined(separator: "; "))"
                }
            } catch {
                message = "Folder sync failed: \(error)"
            }
            DispatchQueue.main.async {
                self?.running = false
                if let message { onFailure(message) }
            }
        }
    }
}
