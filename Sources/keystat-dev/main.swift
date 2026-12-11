import AppKit
import Carbon
import KeystatCore
import KeystatStore
import KeystatSystem
import KeystatUI
import SwiftUI

// Developer tool, not shipped. It never touches the real database: every command takes a path.
//
//   keystat-dev simulate <db> [days]     Feed made-up typing through the real engine into <db>
//   keystat-dev render <db> <out-dir>    Draw each dashboard section and the widgets to PNGs, offscreen
//   keystat-dev spell <word>...          Ask the system spell checker about words
//   keystat-dev secure-input <seconds>   Turn Secure Event Input on for a while and print what the probe sees
//   keystat-dev mic                      Print whether the default microphone is in use
//   keystat-dev keyboards                Print the attached keyboards, the layout, and the label a key would get
//   keystat-dev dashboard-memory <db>    Print this process's memory with a dashboard built, closed and released

// MARK: - Simulation

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct VocabularyChecker: WordChecker {
    let words: Set<String>
    func isKnownWord(_ word: String) -> Bool { words.contains(word.lowercased()) }
}

/// Virtual key codes for an ANSI US layout, so simulated keys land on the right heatmap cells.
let keyCodes: [Character: UInt16] = {
    var map: [Character: UInt16] = [" ": 49, "\n": 36, "\t": 48]
    let plain: [(String, [UInt16])] = [
        ("asdfhgzxcv", [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]), ("bqweryt", [11, 12, 13, 14, 15, 16, 17]),
        ("123465=97-80]ou[ip", [18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35]),
        ("lj'k;\\,/nm.`", [37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 50]),
    ]
    for (characters, codes) in plain {
        for (character, code) in zip(characters, codes) { map[character] = code }
    }
    let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]
    for (symbol, base) in shifted { map[symbol] = map[base] }
    return map
}()

let prose = [
    "the quick brown fox jumps over the lazy dog and then rests under a tree.",
    "we should think about what the people who use this every day would want from it.",
    "thanks for the update, i will review the document through the weekend and reply.",
    "there is no need to rush this, though it would help to have their thoughts by friday.",
    "our plan is to ship the first version, listen, and then improve the rough edges.",
]
let code = [
    "let total = items.count + offset_1;\n", "func render(_ view: View) -> Image {\n\treturn view.snapshot()\n}\n",
    "if (index < limit && !done) { queue.append(index) }\n", "const result = await fetch(url, { method: \"POST\" });\n",
    "for item in items where item.isValid { print(item.name) }\n",
]
let prompts = [
    "can you look at why the test is failing and fix it\n", "the quick brown fox jumps over the lazy dog\n",
    "we should think about what the people who use this every day would want\n",
    "thanks, there is no need to rush this\n",
]
let shell = ["git status\n", "swift build -c release\n", "cd ~/code/project && ls -la\n", "grep -rn \"todo\" src | wc -l\n"]

func simulate(databasePath: String, days: Int) throws {
    let store = try Store(url: URL(fileURLWithPath: databasePath))
    var vocabulary = Set<String>()
    for sentence in prose + prompts {
        for word in sentence.split(whereSeparator: { !$0.isLetter }) { vocabulary.insert(String(word)) }
    }
    var random = SeededGenerator(state: 42)
    let calendar = Calendar.current
    let startOfToday = calendar.startOfDay(for: Date())
    let neighbours: [Character: Character] = ["e": "r", "t": "y", "h": "j", "i": "o", "o": "p", "n": "m", "s": "a", "u": "y", "b": "v", "p": "o", "(": "*", "{": "[", ";": "l"]
    let plan: [(hour: Int, mode: Mode, minutes: Double)] = [
        (9, .chat, 5), (10, .coding, 11), (11, .prose, 9), (11, .coding, 6), (13, .browser, 3),
        (14, .coding, 10), (15, .terminal, 3), (16, .prose, 7), (17, .chat, 5),
    ]
    let baseSpeed: [String: Double] = ["prose": 64, "chat": 60, "coding": 44, "terminal": 46, "browser": 52]

    for dayOffset in stride(from: days - 1, through: 0, by: -1) {
        guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: startOfToday) else { continue }
        for session in plan {
            let sessionStart = day.addingTimeInterval(Double(session.hour) * 3600 + Double.random(in: 0...600, using: &random))
            if sessionStart > Date() { continue }
            let engine = TypingEngine(checker: VocabularyChecker(words: vocabulary))
            engine.setMode(session.mode)
            // Mornings on the laptop's own keyboard, afternoons on a made-up external one; one
            // afternoon session a day on another layout.
            // The late chat session is notes taken during a call.
            engine.duringCall = session.hour == 17
            let keyboard = session.hour < 13 ? KeyboardLabeler.builtIn : "Example Keyboard"
            engine.layout = session.hour == 16
                ? InputLayout(id: "com.apple.keylayout.Dvorak", name: "Dvorak")
                : InputLayout(id: "com.apple.keylayout.US", name: "U.S.")
            var uptime = 10_000.0
            var wall = sessionStart
            func advance(_ seconds: Double) {
                uptime += seconds
                wall += seconds
            }
            func press(_ code: UInt16, _ characters: String, command: Bool = false) {
                engine.handle(KeyInput(uptime: uptime, wall: wall, keyCode: code, characters: characters, command: command, keyboard: keyboard))
            }
            // Faster late morning, slower late afternoon, so peak hours has something to find.
            let hourFactor = (10...11).contains(session.hour) ? 1.2 : (session.hour >= 16 ? 0.88 : 1.0)
            let speed = (baseSpeed[session.mode.id] ?? 50) * hourFactor * Double.random(in: 0.93...1.07, using: &random)
            let interval = 60 / (speed * 5) * 0.62   // corrections and pauses bring the net figure back down
            let texts = session.mode == .coding ? code : (session.mode == .terminal ? shell : prose)
            let end = sessionStart.addingTimeInterval(session.minutes * 60)

            while wall < end {
                // About a third of what is typed in a coding or terminal app is a prompt to an agent.
                let prompting = session.mode.wordRule == .token && Double.random(in: 0...1, using: &random) < 0.35
                for character in (prompting ? prompts : texts).randomElement(using: &random)! {
                    advance(interval * Double.random(in: 0.55...1.6, using: &random))
                    let errorChance = neighbours[character] != nil ? 0.06 : 0.012
                    if Double.random(in: 0...1, using: &random) < errorChance {
                        let wrong = neighbours[character] ?? "x"
                        press(keyCodes[wrong] ?? 7, String(wrong))
                        advance(Double.random(in: 0.25...0.6, using: &random))
                        press(51, "\u{7F}")
                        advance(Double.random(in: 0.15...0.35, using: &random))
                    }
                    press(keyCodes[Character(character.lowercased())] ?? 0, character == "\n" ? "\r" : String(character))
                }
                // Between lines: sometimes navigate or use a shortcut, then think.
                if session.mode.wordRule == .token, Double.random(in: 0...1, using: &random) < 0.5 {
                    for _ in 0..<Int.random(in: 2...9, using: &random) {
                        advance(0.18)
                        press(126, "\u{F700}")
                    }
                    advance(0.4)
                    press(1, "s", command: true)
                }
                // Now and then a stretch of code is rubbed out one character at a time.
                if session.mode.wordRule == .token, Double.random(in: 0...1, using: &random) < 0.12 {
                    for _ in 0..<Int.random(in: 6...12, using: &random) {
                        advance(0.14)
                        press(51, "\u{7F}")
                    }
                }
                advance(Double.random(in: 0.8...9, using: &random))
            }
            engine.endBurst()
            try store.save(engine.drain())
        }
    }
    // A few minutes a day when a made-up app held secure input, so the blind-time views have data.
    let clock = DayClock(calendar: calendar)
    for dayOffset in 0..<days {
        guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: startOfToday) else { continue }
        let blind: [(hour: Int, holder: String, seconds: ClosedRange<Double>)] = [
            (10, "com.apple.Terminal", 40...150), (15, "com.apple.Terminal", 20...90), (9, "com.apple.loginwindow", 5...25),
        ]
        for entry in blind where day.addingTimeInterval(Double(entry.hour + 1) * 3600) <= Date() {
            try store.addBlindTime(day: clock.day(day), hour: entry.hour, holder: entry.holder,
                                   seconds: Double.random(in: entry.seconds, using: &random))
        }
    }
    // Practice on two of the costliest pairs, first done some days back, so the carry-over table
    // has a pair with real work on both sides and one first practised today.
    let costly = try store.pairsToPractise()
    if let first = costly.first, days > 10, let earlier = calendar.date(byAdding: .day, value: -8, to: startOfToday) {
        for offset in [0, 3, 6] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: earlier) else { continue }
            try store.addPractice(day: clock.day(day), pair: first.bigram, PracticeStat(drills: 3, chars: 150, errors: 6, seconds: 48))
        }
    }
    if costly.count > 1 {
        try store.addPractice(day: clock.day(startOfToday), pair: costly[1].bigram, PracticeStat(drills: 1, chars: 52, errors: 3, seconds: 17))
    }
    let inventory = try store.inventory()
    print("Simulated \(days) days into \(databasePath)")
    for table in inventory { print("  \(table.table): \(table.rows) rows") }
}

// MARK: - Rendering

func render<Content: View>(_ view: Content, size: NSSize, dark: Bool = false, to url: URL) throws {
    // Set the appearance on the app, the window and the drawing context: an offscreen view otherwise
    // takes its text colours from the system setting and its backgrounds from the window.
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    NSApp.appearance = appearance
    let hosting = NSHostingView(rootView: view
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(dark ? .dark : .light))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    // Charts and pickers finish drawing on the next turns of the run loop.
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        throw CocoaError(.fileWriteUnknown)
    }
    appearance.performAsCurrentDrawingAppearance {
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    }
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url)
    print("wrote \(url.path)")
}

/// A panel filled from the database the way the agent fills it.
func panelModel(store: Store, live: Bool) throws -> PanelModel {
    let model = PanelModel()
    let range = DayRange.today()
    let rules = try store.loadSettings().rules
    model.snapshot.today = try store.totals(in: range)
    model.snapshot.byMode = try store.totalsByMode(in: range)
        .compactMap { entry in rules.mode(id: entry.key).map { (mode: $0, totals: entry.value) } }
        .sorted { $0.totals.activeSeconds > $1.totals.activeSeconds }
    model.snapshot.byHour = try store.totalsByHour(in: range)
    model.snapshot.blindSeconds = try store.blindSeconds(in: range)
    model.snapshot.goal = try store.goalStatus(settings: try store.loadSettings())
    model.snapshot.status = .capturing(mode: .coding, app: "Cursor")
    if live { model.snapshot.live = LiveBurst(duration: 12, chars: 70, words: 12, cleanWords: 11, cleanChars: 58) }
    return model
}

/// Made-up rankings for the Boards section, saved beside the throwaway database the way
/// `keystat-sync ranks` saves real ones. Nothing here came from a server.
func writeDemoBoards(beside databaseURL: URL, hidden: Bool = false) throws {
    let week = Boards.week(of: Date())
    let people: [(handle: String, speed: Double, accuracy: Double, days: Int, minutes: Double)] = [
        ("quiet_keys", 78.4, 0.972, 4, 412), ("mara-types", 71.9, 0.981, 5, 388), ("demo_you", 66.2, 0.964, 3, 236),
        ("tab_not_spaces", 66.2, 0.951, 2, 190), ("o11y", 58.7, 0.989, 5, 305), ("lena", 52.3, 0.947, 1, 141),
    ]
    func view(_ period: String, _ mode: String, _ metric: String, scale: Double) -> BoardsCache.View {
        // Single modes hold a share of the week's minutes; under 120 of them nobody is ranked.
        let share = mode == "all" ? 1.0 : (mode == "coding" ? 0.55 : (mode == "prose" ? 0.4 : 0.08))
        let entries = people.map { person -> (handle: String, value: Double, minutes: Double) in
            let value = metric == "speed" ? person.speed * (mode == "coding" ? 0.8 : 1) : (metric == "accuracy" ? person.accuracy : Double(person.days) * scale)
            return (person.handle, value, (person.minutes * share * scale).rounded())
        }
        let qualified = entries.filter { $0.minutes >= Double(Boards.minimumActiveMinutes) }.sorted { $0.value > $1.value }
        var rows: [BoardsCache.Row] = []
        for (index, entry) in qualified.filter({ !(hidden && $0.handle == "demo_you") }).enumerated() {
            let rank = rows.last.flatMap { $0.value == entry.value ? $0.rank : nil } ?? index + 1
            rows.append(BoardsCache.Row(rank: rank, handle: entry.handle, value: entry.value, activeMinutes: entry.minutes))
        }
        let own = entries.first { $0.handle == "demo_you" }!
        let ranked = rows.first { $0.handle == "demo_you" }
        let short = own.minutes < Double(Boards.minimumActiveMinutes)
        let place = short ? nil : 1 + rows.filter { $0.value > own.value }.count
        let you = BoardsCache.You(
            handle: "demo_you", value: own.value, activeMinutes: own.minutes, hidden: hidden, ranked: ranked != nil, rank: place,
            reason: short ? "\(Int(own.minutes)) of the \(Boards.minimumActiveMinutes) active minutes needed" : (hidden ? "your rank is hidden" : nil)
        )
        return BoardsCache.View(week: period, mode: mode, metric: metric, rows: rows, you: you)
    }
    var views: [BoardsCache.View] = []
    for (period, scale) in [(week, 1.0), ("all", 6.0)] {
        for mode in ["all"] + Boards.modes {
            for metric in Boards.metrics { views.append(view(period, mode, metric, scale: scale)) }
        }
    }
    let cache = BoardsCache(fetchedAt: Date(), handle: "demo_you", hidden: hidden, week: week, boards: [
        BoardsCache.Board(code: "k7m2p9qx", name: "Friday typists", views: views),
        BoardsCache.Board(code: Boards.globalBoard, name: "Global", views: views),
    ])
    try BoardsFiles(databaseURL: databaseURL).save(cache)
}

func renderAll(databasePath: String, outputDirectory: String) throws {
    _ = NSApplication.shared
    let output = URL(fileURLWithPath: outputDirectory, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let store = try Store(url: URL(fileURLWithPath: databasePath))
    // The goal line and card only draw when a goal is set. The database is a throwaway one, so
    // give it a goal and a break reminder if it has none.
    try store.updateSettings {
        if $0.dailyGoal == nil { $0.dailyGoal = DailyGoal(kind: .activeMinutes, target: 30) }
        if $0.breakAfterMinutes == nil { $0.breakAfterMinutes = 50 }
        $0.fatigueNudges = true
        $0.weeklyReportNotification = true
    }
    try writeDemoBoards(beside: store.url)
    let heights: [DashboardSection: CGFloat] = [.overview: 2060, .keyboard: 1100, .bigrams: 700, .apps: 860, .boards: 900, .store: 1800]
    for section in DashboardSection.allCases where section != .practice {
        let model = DashboardModel(store: store)
        model.period = section == .overview ? .week : .month
        let name = section.rawValue.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "&", with: "and")
        try render(DashboardView(model: model, section: section), size: NSSize(width: 980, height: heights[section] ?? 900),
                   to: output.appendingPathComponent("\(name).png"))
    }
    // Practice with a line half typed, one character wrong, through the same calls the text field makes.
    for dark in [false, true] {
        var clock = Date()
        let session = PracticeSession(store: store, now: { clock })
        session.prepare()
        if let text = session.drill?.text {
            session.attempt = String(text.prefix(1))
            session.attemptChanged()
            clock += 9
            var typed = Array(text.prefix(text.count / 2))
            if typed.count > 6 { typed[5] = typed[5] == "x" ? "y" : "x" }
            session.attempt = String(typed)
            session.attemptChanged()
        }
        try render(DashboardView(model: DashboardModel(store: store), section: .practice, practice: session),
                   size: NSSize(width: 980, height: 760), dark: dark,
                   to: output.appendingPathComponent(dark ? "practice-dark.png" : "practice.png"))
    }
    // The shareable card, through the same renderer `keystat card` uses.
    let card = try store.shareCard(settings: try store.loadSettings())
    for dark in [false, true] {
        let url = output.appendingPathComponent(dark ? "share-card-dark.png" : "share-card.png")
        try MainActor.assumeIsolated { try ShareCardView.png(card: card, dark: dark) }.write(to: url)
        print("wrote \(url.path)")
    }
    // The overview with a mode scored as code picked in the filter: lines per minute, no burst tile.
    let coding = DashboardModel(store: store)
    coding.period = .week
    coding.modeFilter = Mode.coding.id
    try render(DashboardView(model: coding, section: .overview), size: NSSize(width: 980, height: 1540),
               to: output.appendingPathComponent("overview-coding.png"))
    let today = DashboardModel(store: store)
    try render(DashboardView(model: today, section: .overview), size: NSSize(width: 980, height: 1540), dark: true,
               to: output.appendingPathComponent("overview-today-dark.png"))
    for (name, dark, live) in [("panel", false, false), ("panel-live-dark", true, true)] {
        try render(MenuBarPanelView(model: panelModel(store: store, live: live), actions: PanelActions()),
                   size: NSSize(width: MenuBarPanelView.width, height: 470), dark: dark,
                   to: output.appendingPathComponent("\(name).png"))
    }
    let states: [(String, PanelSnapshot.Status)] = [
        ("panel-needs-permission", .needsPermission), ("panel-paused", .paused(until: Date().addingTimeInterval(3600))),
        ("panel-excluded", .excluded(app: "1Password")),
    ]
    for (name, status) in states {
        let model = PanelModel()
        model.snapshot.status = status
        try render(MenuBarPanelView(model: model, actions: PanelActions()),
                   size: NSSize(width: MenuBarPanelView.width, height: 230), to: output.appendingPathComponent("\(name).png"))
    }
    // The Boards section as someone who never registered sees it: a data folder with no rankings.
    let empty = output.appendingPathComponent("no-boards", isDirectory: true)
    try? FileManager.default.removeItem(at: empty)
    try render(BoardsView(databaseURL: empty.appendingPathComponent("keystat.sqlite")).padding(24).frame(maxHeight: .infinity, alignment: .top),
               size: NSSize(width: 670, height: 700), to: output.appendingPathComponent("boards-not-registered.png"))
    try render(BoardsView(databaseURL: empty.appendingPathComponent("keystat.sqlite")).padding(24).frame(maxHeight: .infinity, alignment: .top),
               size: NSSize(width: 670, height: 700), dark: true, to: output.appendingPathComponent("boards-not-registered-dark.png"))
    // Rank hidden, and a mode with too little typing to be ranked, at the window's narrowest.
    let hidden = output.appendingPathComponent("hidden-boards", isDirectory: true)
    try writeDemoBoards(beside: hidden.appendingPathComponent("keystat.sqlite"), hidden: true)
    try render(BoardsView(databaseURL: hidden.appendingPathComponent("keystat.sqlite"), mode: Mode.terminal.id).padding(24).frame(maxHeight: .infinity, alignment: .top),
               size: NSSize(width: 670, height: 760), to: output.appendingPathComponent("boards-hidden-terminal.png"))
    try render(BoardsView(databaseURL: hidden.appendingPathComponent("keystat.sqlite"), metric: "consistency").padding(24).frame(maxHeight: .infinity, alignment: .top),
               size: NSSize(width: 670, height: 900), dark: true, to: output.appendingPathComponent("boards-hidden-consistency-dark.png"))
    try render(OnboardingView(permissionGranted: false, onContinue: {}, onQuit: {}), size: NSSize(width: 560, height: 470),
               to: output.appendingPathComponent("onboarding.png"))
    try renderWidgets(store: store, output: output)
}

// MARK: - Dashboard memory

/// Resident size and physical footprint of this process, in megabytes.
func memoryMB() -> (resident: Double, footprint: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return (.nan, .nan) }
    return (Double(info.resident_size) / 1_048_576, Double(info.phys_footprint) / 1_048_576)
}

/// Builds the dashboard window the way the agent does, drawn offscreen, and prints memory at each
/// step: before, with it built, after `close()` with everything still referenced, and after the
/// window, hosting view and model are let go. Several rounds, because the first one also loads
/// SwiftUI and Charts, which never unload.
func dashboardMemory(databasePath: String, rounds: Int = 5) throws {
    _ = NSApplication.shared
    let store = try Store(url: URL(fileURLWithPath: databasePath))
    func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5)) }
    func report(_ label: String) {
        let memory = memoryMB()
        print(String(format: "%@  resident %.1f MB  footprint %.1f MB", label.padding(toLength: 34, withPad: " ", startingAt: 0), memory.resident, memory.footprint))
    }
    settle()
    report("start")
    for round in 1...rounds {
        weak var weakModel: DashboardModel?
        weak var weakWindow: NSWindow?
        weak var weakView: NSView?
        // A command-line tool has no event loop draining autoreleased objects, as the agent's does,
        // so each round gets a pool of its own. Without it nothing here would ever be freed.
        autoreleasepool {
            let model = DashboardModel(store: store)
            model.period = .month
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: DashboardView(model: model, section: .overview))
            window.contentView = hosting
            weakModel = model
            weakWindow = window
            weakView = hosting
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            autoreleasepool { settle() }
            report("round \(round): dashboard built")
            window.close()
            autoreleasepool { settle() }
            report("round \(round): closed, still held")
            window.contentView = nil
        }
        autoreleasepool { settle() }
        report("round \(round): closed and released")
        // Memory only comes back if nothing else still holds these.
        print("          still alive: model \(weakModel != nil), window \(weakWindow != nil), hosting view \(weakView != nil)")
    }
}

// MARK: - Secure input

func describe(_ status: SecureInputStatus) -> String {
    "active=\(status.active) pid=\(status.pid.map(String.init) ?? "nil") bundle_id=\(status.bundleID ?? "nil") "
        + "app_name=\(status.appName ?? "nil") holder=\(status.holder)"
}

/// Holds Secure Event Input for `seconds`, printing the probe's reading once a second.
/// While it runs, no app's event tap sees keys.
func secureInput(seconds: Int) {
    print("this process: pid \(ProcessInfo.processInfo.processIdentifier)")
    print("before:  \(describe(SecureInputProbe.read()))")
    let enabled = EnableSecureEventInput()
    print("EnableSecureEventInput returned \(enabled)")
    for second in 1...max(1, seconds) {
        Thread.sleep(forTimeInterval: 1)
        print("t+\(second)s:   \(describe(SecureInputProbe.read()))")
    }
    let disabled = DisableSecureEventInput()
    print("DisableSecureEventInput returned \(disabled)")
    print("after:   \(describe(SecureInputProbe.read()))")
}

// MARK: - Keyboards

/// Prints what the keyboard probe reads here, and the label a key event would get if it came from
/// the keyboard used last. Reads only; no event tap, no permission.
func printKeyboards() {
    let attached = KeyboardProbe.attachedKeyboards()
    print("attached keyboards: \(attached.count)")
    for keyboard in attached {
        print("  name=\(keyboard.name ?? "nil") built_in=\(keyboard.builtIn)")
    }
    if let layout = KeyboardProbe.currentLayout() {
        print("layout: id=\(layout.id) name=\(layout.name)")
    } else {
        print("layout: NOT READABLE")
    }
    // The type key events carry for the keyboard used last, read from the event source's state.
    let type = CGEventSource(stateID: .hidSystemState).map { Int($0.keyboardType) }
    print("keyboard type of the keyboard used last: \(type.map(String.init) ?? "nil")")
    if let type {
        var labeler = KeyboardLabeler()
        print("label for a key of that type: \(labeler.label(eventType: type, attached: attached) ?? "nil (unknown)")")
    }
}

// MARK: - Entry

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case "simulate" where arguments.count >= 2:
        try simulate(databasePath: arguments[1], days: arguments.count > 2 ? Int(arguments[2]) ?? 10 : 10)
    case "render" where arguments.count == 3:
        try renderAll(databasePath: arguments[1], outputDirectory: arguments[2])
    case "spell" where arguments.count >= 2:
        let checker = SpellWordChecker()
        print("languages: \(checker.languages.joined(separator: ", "))")
        for word in arguments.dropFirst() {
            print("\(word): \(checker.isKnownWord(word) ? "known" : "NOT known")")
        }
    case "mic" where arguments.count == 1:
        print("default input device: \(MicrophoneProbe.read())")
    case "keyboards" where arguments.count == 1:
        printKeyboards()
    case "dashboard-memory" where arguments.count == 2:
        try dashboardMemory(databasePath: arguments[1])
    case "secure-input" where arguments.count == 2:
        guard let seconds = Int(arguments[1]), (1...60).contains(seconds) else {
            print("secure-input needs a number of seconds from 1 to 60")
            exit(2)
        }
        secureInput(seconds: seconds)
    default:
        print("usage: keystat-dev simulate <db> [days] | render <db> <out-dir> | spell <word>... | secure-input <seconds> | keyboards | mic | dashboard-memory <db>")
        exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("keystat-dev: \(error)\n".utf8))
    exit(1)
}
