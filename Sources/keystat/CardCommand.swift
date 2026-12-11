import Foundation
import KeystatCore
import KeystatStore
import KeystatUI

/// `keystat card`: last complete week's totals as a PNG for sharing.
func cardCommand() throws {
    let dark = flag("--dark")
    let out = option("--out") ?? "keystat-week.png"
    guard arguments.isEmpty else { throw CLIError(message: "Usage: keystat card [--out <path>] [--dark]", code: 2) }
    let store = try openStore(mustExist: true)
    let card = try store.shareCard(settings: try store.loadSettings())
    guard card.hasData else {
        throw CLIError(message: "No typing recorded in the last complete week (\(card.week.from) to \(card.week.to)), so no card was written.")
    }
    let url = URL(fileURLWithPath: out)
    // Top-level code runs on the main thread, which is where SwiftUI must render.
    let data = try MainActor.assumeIsolated { try ShareCardView.png(card: card, dark: dark) }
    try data.write(to: url, options: .atomic)
    if json {
        try emit([
            "path": url.path, "from": card.week.from, "to": card.week.to, "width": 1200, "height": 630,
            "shows": ["active_seconds", "sentence_net_wpm", "code_lines_per_minute", "accuracy", "share_of_active_time_by_mode", "dates"],
        ] as [String: Any])
    } else {
        print("Wrote \(url.path): \(card.week.from) to \(card.week.to).")
        print("It shows active time, speed in sentences and code, accuracy and the split by mode. No keys, letter pairs, app names or hours.")
    }
}
