import Foundation
import KeystatStore

/// `keystat board …`: leaderboards. This tool opens no connection itself; it starts
/// `keystat-sync`, found beside it, and lets that program's output through.
func boardCommand() throws -> Int32 {
    let subcommand = arguments.isEmpty ? "ranks" : arguments.removeFirst()
    let known = ["ranks", "server", "register", "create", "join", "leave", "preview", "push", "hide", "delete-me"]
    guard known.contains(subcommand) else {
        throw CLIError(message: "Unknown board command \"\(subcommand)\". Use one of: \(known.joined(separator: ", ")).", code: 2)
    }
    guard SyncTool.url != nil else {
        throw CLIError(message: "\(SyncTool.name) is missing: it should sit beside the keystat command. Leaderboards cannot work without it.")
    }
    if subcommand == "delete-me",
       !confirm("This deletes your handle, your board memberships and every day you sent from the server, and removes boards.json from this Mac.") {
        print("Nothing was deleted.")
        return 0
    }
    return SyncTool.run([subcommand] + arguments, databaseURL: Store.defaultURL, capture: false).status
}
