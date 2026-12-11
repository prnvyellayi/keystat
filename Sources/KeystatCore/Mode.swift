import Foundation

/// How a mode decides what a "clean word" is.
public enum WordRule: String, Codable, Sendable, CaseIterable {
    /// A run of letters committed by a separator, typed with no backspace and found in the dictionary.
    case dictionary
    /// A run of identifier characters or a run of symbols, typed with no backspace.
    case token
}

public struct Mode: Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var wordRule: WordRule

    public init(id: String, name: String, wordRule: WordRule) {
        self.id = id
        self.name = name
        self.wordRule = wordRule
    }

    public static let prose = Mode(id: "prose", name: "Prose", wordRule: .dictionary)
    public static let coding = Mode(id: "coding", name: "Coding", wordRule: .token)
    public static let terminal = Mode(id: "terminal", name: "Terminal", wordRule: .token)
    public static let chat = Mode(id: "chat", name: "Chat", wordRule: .dictionary)
    public static let browser = Mode(id: "browser", name: "Browser", wordRule: .dictionary)
    /// Apps that no rule covers.
    public static let other = Mode(id: "other", name: "Other", wordRule: .dictionary)

    /// Sentences typed in a coding or terminal app: prompts to an agent, commit messages. Typing
    /// lands here by what was typed, not by app, so no app is assigned to it by default.
    public static let prompting = Mode(id: "prompting", name: "Prompting", wordRule: .dictionary)

    public static let builtIn: [Mode] = [.prose, .coding, .terminal, .prompting, .chat, .browser, .other]
}

public enum AppResolution: Equatable, Sendable {
    case mode(Mode)
    /// Nothing is recorded for this app, not even counts.
    case excluded
}

/// Maps a frontmost app's bundle identifier to a mode.
///
/// Precedence: user exclusion, user override, default exclusion, default mode, `other`.
public struct ModeRules: Codable, Equatable, Sendable {
    /// Lowercased bundle ID to mode ID.
    public var overrides: [String: String]
    /// Lowercased bundle IDs the user excluded.
    public var excluded: Set<String>
    public var customModes: [Mode]

    public init(overrides: [String: String] = [:], excluded: Set<String> = [], customModes: [Mode] = []) {
        self.overrides = overrides
        self.excluded = excluded
        self.customModes = customModes
    }

    public var allModes: [Mode] { Mode.builtIn + customModes }

    /// Ids of the modes scored by a rule: `.dictionary` for sentences, `.token` for code.
    public func modeIDs(rule: WordRule) -> [String] {
        allModes.filter { $0.wordRule == rule }.map(\.id)
    }

    public func mode(id: String) -> Mode? {
        allModes.first { $0.id == id }
    }

    public func resolve(bundleID: String?) -> AppResolution {
        guard let raw = bundleID, !raw.isEmpty else { return .mode(.other) }
        let id = raw.lowercased()
        if excluded.contains(id) { return .excluded }
        if let modeID = overrides[id], let mode = mode(id: modeID) { return .mode(mode) }
        if Self.matches(id, Self.defaultExcluded) { return .excluded }
        for (mode, patterns) in Self.defaultApps where Self.matches(id, patterns) {
            return .mode(mode)
        }
        return .mode(.other)
    }

    public mutating func assign(bundleID: String, to mode: Mode) {
        let id = bundleID.lowercased()
        excluded.remove(id)
        overrides[id] = mode.id
    }

    public mutating func exclude(bundleID: String) {
        let id = bundleID.lowercased()
        overrides.removeValue(forKey: id)
        excluded.insert(id)
    }

    /// Removes any user rule for the app, so the defaults apply again.
    public mutating func reset(bundleID: String) {
        let id = bundleID.lowercased()
        overrides.removeValue(forKey: id)
        excluded.remove(id)
    }

    /// Adds a custom mode. Returns nil if the name is empty or its ID is already taken.
    @discardableResult
    public mutating func addCustomMode(name: String, wordRule: WordRule) -> Mode? {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let id = String(slug).split(separator: "-").joined(separator: "-")
        guard !id.isEmpty, mode(id: id) == nil else { return nil }
        let mode = Mode(id: id, name: name, wordRule: wordRule)
        customModes.append(mode)
        return mode
    }

    // A trailing `*` makes a pattern a prefix match. All patterns are lowercased.
    static func matches(_ id: String, _ patterns: [String]) -> Bool {
        patterns.contains { pattern in
            pattern.hasSuffix("*") ? id.hasPrefix(pattern.dropLast()) : id == pattern
        }
    }

    public static let ownBundleID = "app.keystat.keystat"

    public static let defaultApps: [(Mode, [String])] = [
        (.prose, [
            "com.apple.iwork.pages", "com.microsoft.word", "com.apple.notes", "notion.id",
            "md.obsidian", "com.apple.mail",
        ]),
        (.coding, [
            "com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders",
            "com.todesktop.230313mzl4w4u92", "com.jetbrains.*", "com.google.android.studio",
            "dev.zed.zed", "com.sublimetext.*",
        ]),
        (.terminal, [
            "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty",
        ]),
        (.chat, [
            "com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2",
            "com.apple.mobilesms", "net.whatsapp.whatsapp", "desktop.whatsapp", "com.hnc.discord",
        ]),
        (.browser, [
            "com.apple.safari", "com.google.chrome", "company.thebrowser.browser", "org.mozilla.firefox",
        ]),
    ]

    /// Password managers, plus Keystat's own windows. Banking apps differ per person and are added by the user.
    public static let defaultExcluded: [String] = [
        ownBundleID,
        "com.apple.passwords", "com.apple.keychainaccess",
        "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    ]
}
