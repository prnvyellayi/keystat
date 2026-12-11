import Foundation
import KeystatCore
import KeystatStore

// `keystat-sync`: the only program in Keystat that opens a network connection. It reads daily
// aggregates from the store and talks to the leaderboard service. The agent, the dashboard and
// the `keystat` CLI start it as a child process and never connect to anything themselves.
//
// Nothing is sent before a handle is registered, and `preview` prints exactly what `push` sends.

let usage = """
keystat-sync: opt-in leaderboards. Sends daily aggregates only; never what you type.

  keystat-sync server <url>       Use another leaderboard server (https, or http://localhost)
                                  instead of \(PublicService.address)
  keystat-sync register <handle>  Register a handle (3 to 24 of A-Z a-z 0-9 _ -)
  keystat-sync create <name>      Create a board and join it; prints its code
  keystat-sync join <code>        Join a board (`global` is the board of everyone who opted in)
  keystat-sync leave <code>       Leave a board; leaving your last one deletes what you sent
  keystat-sync preview            Print exactly what `push` would send, and send nothing
  keystat-sync push               Send the last \(Boards.pushDays) days
  keystat-sync ranks              Fetch rankings, print them, and save them for the dashboard
  keystat-sync hide on|off        Hide your rank on every board, or show it again
  keystat-sync delete-me          Delete everything you sent, and your handle
"""

func warn(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let files = BoardsFiles()

enum PublicService {
    /// The public Keystat board service, used until `keystat board server` names another. A
    /// static, not a top-level `let`: the usage text above is built before any top-level value
    /// declared after it exists.
    static let address = "https://keystat-boards.vercel.app"
}

/// The server to use when none has been saved. `KEYSTAT_BOARDS_SERVER` replaces the public one;
/// set to nothing it means "no default", which is how the tests keep away from the real service.
func defaultServer() throws -> String {
    guard let override = ProcessInfo.processInfo.environment["KEYSTAT_BOARDS_SERVER"] else { return PublicService.address }
    if override.isEmpty {
        throw SyncError(message: "No leaderboard server is set. Run `keystat board server <url>` first.")
    }
    do { return try Boards.serverAddress(override) } catch let error as BoardsError { throw SyncError(message: error.description) }
}

func credentials() throws -> BoardsCredentials {
    if let saved = try files.loadCredentials() { return saved }
    return BoardsCredentials(server: try defaultServer())
}

func registeredClient() throws -> Client {
    let saved = try credentials()
    guard saved.isRegistered else {
        throw SyncError(message: "No handle registered yet. Run `keystat board register <handle>`.")
    }
    return try Client(credentials: saved)
}

func jsonBody(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

func boardCode(_ text: String) throws -> String {
    let code = text.lowercased()
    guard Boards.isValidCode(code) else { throw SyncError(message: "Not a board code: \(text).") }
    return code
}

/// The days `push` sends, built from the store. Reads only; a missing database is an error
/// rather than a reason to create one.
func daysToSend() throws -> [BoardDay] {
    guard FileManager.default.fileExists(atPath: Store.defaultURL.path) else {
        throw SyncError(message: "No data yet: Keystat has not run on this Mac.")
    }
    let store = try Store()
    let settings = try store.loadSettings()
    let range = DayRange.last(Boards.pushDays)
    return Boards.days(
        totals: try store.totalsByDayAndMode(in: range), bursts: try store.bursts(in: range),
        goal: settings.dailyGoal, rules: settings.rules
    )
}

// MARK: - Commands

func setServer(_ text: String) throws {
    let address: String
    do { address = try Boards.serverAddress(text) } catch let error as BoardsError { throw SyncError(message: error.description) }
    if let saved = try files.loadCredentials(), saved.isRegistered, saved.server != address {
        throw SyncError(message: "You are registered as \(saved.handle ?? "?") on \(saved.server). Run `keystat board delete-me` there before changing server.")
    }
    var saved = try files.loadCredentials() ?? BoardsCredentials(server: address)
    saved.server = address
    try files.save(saved)
    print("Leaderboard server set to \(address). Nothing has been sent.")
    print("Next: keystat board register <handle>")
}

func register(_ handle: String) throws {
    var saved = try credentials()
    if saved.isRegistered {
        throw SyncError(message: "Already registered as \(saved.handle ?? "?") on \(saved.server).")
    }
    guard Boards.isValidHandle(handle) else {
        throw SyncError(message: "A handle is 3 to 24 of A-Z a-z 0-9 _ -. It is public: use your name or email only if you mean to.")
    }
    let answer = try Client(credentials: saved).send("POST", "/v1/installs", body: try jsonBody(["handle": handle]), signed: false)
    guard let installID = answer["install_id"] as? String, let secret = answer["secret"] as? String, !installID.isEmpty, !secret.isEmpty else {
        throw SyncError(message: "The server's answer had no install id or secret.")
    }
    saved.handle = handle
    saved.installID = installID
    saved.secret = secret
    try files.save(saved)
    print("Registered as \(handle). Only the handle has been sent so far.")
    print("Join a board to start sharing: keystat board join global, or keystat board create <name>.")
    print("Once you are on a board, this is what is sent:")
    for line in Boards.shared { print("  - \(line)") }
    print(Boards.neverShared)
    print("See it first with: keystat board preview")
}

func create(_ name: String) throws {
    let answer = try registeredClient().send("POST", "/v1/boards", body: try jsonBody(["name": name]))
    guard let code = answer["code"] as? String, Boards.isValidCode(code) else {
        throw SyncError(message: "The server's answer had no board code.")
    }
    print("Created the board and joined it. Its code is \(code)")
    print("Anyone with the code can join: keystat board join \(code). You have no extra powers on it.")
}

func join(_ text: String) throws {
    let code = try boardCode(text)
    let answer = try registeredClient().send("POST", "/v1/boards/\(code)/join")
    let name = (answer["name"] as? String).map { BoardsCache.printable($0, limit: 40) } ?? code
    print("Joined \(name) (\(code)). Your days are sent by `keystat board push`, and hourly while Keystat runs.")
}

func leave(_ text: String) throws {
    let code = try boardCode(text)
    let answer = try registeredClient().send("DELETE", "/v1/boards/\(code)/membership")
    print("Left \(code).")
    if answer["days_deleted"] as? Bool == true {
        print("That was your last board, so the server deleted every day you sent.")
    }
}

func preview() throws {
    let days = try daysToSend()
    if days.isEmpty { warn("Nothing to send: no typing in the last \(Boards.pushDays) days.") }
    for day in days {
        print("PUT \(day.path)")
        print(String(decoding: try day.body(), as: UTF8.self))
    }
}

func push() throws -> Int32 {
    let client = try registeredClient()
    let days = try daysToSend()
    guard !days.isEmpty else {
        print("Nothing to send: no typing in the last \(Boards.pushDays) days.")
        return 0
    }
    var refused = 0
    for day in days {
        do {
            let answer = try client.send("PUT", day.path, body: try day.body())
            if answer["ranked"] as? Bool == false {
                let reason = (answer["reason"] as? String).map { BoardsCache.printable($0, limit: 200) } ?? "no reason given"
                print("\(day.day) sent, but not ranked: \(reason)")
            } else {
                print("\(day.day) sent")
            }
        } catch let error as SyncError where error.status == 400 {
            // One day the server will not take does not hold back the others.
            refused += 1
            warn("\(day.day) REFUSED. \(error.message)")
        } catch let error as SyncError where error.status == 409 {
            throw SyncError(message: "Nothing sent: you are not on a board. Run `keystat board join global` or `keystat board create <name>`.")
        }
    }
    if refused > 0 {
        warn("\(refused) of \(days.count) days were refused.")
        return 1
    }
    return 0
}

func formatted(_ value: Double?, metric: String) -> String {
    guard let value else { return "–" }
    switch metric {
    case "accuracy": return String(format: "%.1f%%", value * 100)
    case "consistency": return "\(Int(value)) day\(Int(value) == 1 ? "" : "s")"
    default: return String(format: "%.1f WPM", value)
    }
}

func ranks() throws {
    let client = try registeredClient()
    let me = try client.send("GET", "/v1/me")
    let week = Boards.week(of: Date())
    let decoder = JSONDecoder()
    var boards: [BoardsCache.Board] = []
    for entry in me["boards"] as? [[String: Any]] ?? [] {
        guard let code = entry["code"] as? String, Boards.isValidCode(code) else { continue }
        var views: [BoardsCache.View] = []
        for period in [week, "all"] {
            for mode in ["all"] + Boards.modes {
                for metric in Boards.metrics {
                    let answer = try client.send("GET", "/v1/boards/\(code)?week=\(period)&mode=\(mode)&metric=\(metric)")
                    let data = try JSONSerialization.data(withJSONObject: answer)
                    guard let view = try? decoder.decode(BoardsCache.View.self, from: data) else {
                        throw SyncError(message: "The server's answer for board \(code) was not a ranking.")
                    }
                    views.append(view)
                }
            }
        }
        boards.append(BoardsCache.Board(code: code, name: entry["name"] as? String ?? code, views: views))
    }
    let cache = BoardsCache(
        fetchedAt: Date(), handle: client.credentials.handle ?? "", hidden: me["hidden"] as? Bool ?? false,
        week: week, boards: boards
    ).sanitized()
    try files.save(cache)

    guard !cache.boards.isEmpty else {
        print("You are not on a board. Run `keystat board join global` or `keystat board create <name>`.")
        return
    }
    print("\(Boards.notice) Week \(week), all modes.\(cache.hidden ? " Your rank is hidden from others." : "")")
    for board in cache.boards {
        print("\n\(board.name) (\(board.code))")
        for metric in Boards.metrics {
            guard let view = board.view(week: week, mode: "all", metric: metric) else { continue }
            print("  By \(metric)")
            for row in view.rows.prefix(10) {
                let mark = row.handle == cache.handle ? "  <- you" : ""
                let rank = String(row.rank).padding(toLength: 3, withPad: " ", startingAt: 0)
                let handle = row.handle.padding(toLength: 24, withPad: " ", startingAt: 0)
                print("    \(rank) \(handle) \(formatted(row.value, metric: metric))\(mark)")
            }
            if view.rows.isEmpty { print("    Nobody is ranked yet: it takes \(Boards.minimumActiveMinutes) active minutes in the week.") }
            if !view.you.ranked {
                print("    You: \(formatted(view.you.value, metric: metric)), not ranked: \(view.you.reason ?? "no reason given")")
            }
        }
    }
}

func hide(_ text: String) throws {
    guard text == "on" || text == "off" else { throw SyncError(message: "Use `hide on` or `hide off`.") }
    let hidden = text == "on"
    try registeredClient().send("PUT", "/v1/me", body: try jsonBody(["hidden": hidden]))
    print(hidden
        ? "Your rank is hidden on every board. You are still a member and still see your own figure."
        : "Your rank is shown again.")
}

func deleteMe() throws {
    let saved = try credentials()
    if saved.isRegistered {
        try Client(credentials: saved).send("DELETE", "/v1/me")
        print("The server deleted your handle, your board memberships and every day you sent.")
    }
    try files.removeAll()
    print("Removed boards.json and the saved rankings from this Mac.")
}

// MARK: - Entry

var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.isEmpty ? "help" : arguments.removeFirst()

func oneArgument(_ what: String) throws -> String {
    guard arguments.count == 1, !arguments[0].isEmpty else {
        throw SyncError(message: "`\(command)` needs \(what).")
    }
    return arguments[0]
}

do {
    switch command {
    case "server": try setServer(try oneArgument("a server address"))
    case "register": try register(try oneArgument("a handle"))
    case "create":
        guard !arguments.isEmpty else { throw SyncError(message: "`create` needs a board name.") }
        try create(arguments.joined(separator: " "))
    case "join": try join(try oneArgument("a board code"))
    case "leave": try leave(try oneArgument("a board code"))
    case "preview": try preview()
    case "push": exit(try push())
    case "ranks": try ranks()
    case "hide": try hide(try oneArgument("on or off"))
    case "delete-me": try deleteMe()
    case "help", "--help", "-h": print(usage)
    default:
        warn("Unknown command \"\(command)\".\n")
        warn(usage)
        exit(2)
    }
} catch let error as SyncError {
    warn("keystat-sync: \(error.message)")
    exit(1)
} catch {
    warn("keystat-sync: \(error)")
    exit(1)
}
