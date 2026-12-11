import Foundation

/// What one editor window says it is doing right now, read from the live file its extension keeps.
///
/// The extension can see what the app cannot: whether typing landed in a real code document, and
/// in which language. Like a spool line, the file comes from outside the app and any program
/// running as the same user can write one, so it is accepted only in exactly the expected shape.
/// It carries a language name, a focus flag and times; it has no room for text.
public struct EditorHint: Equatable, Sendable {
    public var writer: String
    public var editor: String
    /// When the extension wrote this.
    public var time: Date
    /// The editor window is in front.
    public var focused: Bool
    /// Language of the document in front. Nil when the editor shows no document that counts.
    public var language: String?
    /// When typing last landed in that document. Nil if it has not.
    public var lastTyped: Date?

    public init(writer: String, editor: String, time: Date, focused: Bool, language: String?, lastTyped: Date?) {
        self.writer = writer
        self.editor = editor
        self.time = time
        self.focused = focused
        self.language = language
        self.lastTyped = lastTyped
    }

    /// A file larger than this is rejected unread. The extension writes under half of it.
    public static let maximumBytes = 1024
    /// A hint older than this vouches for nothing: the extension rewrites its file every 5 seconds
    /// while its window is focused, so an older one means the window is gone or stuck.
    public static let freshFor: TimeInterval = 12
    /// The extension and the app read the same clock; a hint from further ahead than this is not believed.
    public static let clockSlack: TimeInterval = 5
    /// Typing reaches the document this long before or after the app sees the keys, at most.
    public static let slackBeforeBurst: TimeInterval = 1
    public static let slackAfterBurst: TimeInterval = 2

    /// Parses the contents of a live file. Returns nil for anything that is not a well-formed version 1 hint.
    public static func parse(_ data: Data, now: Date = Date()) -> EditorHint? {
        guard data.count <= maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              integer(object["v"]) == 1,
              let writer = object["w"] as? String, EditorRecord.isWriterID(writer),
              let editor = object["editor"] as? String, matches(editor, allowed: lowercaseLetters, maximum: 16),
              let written = integer(object["ts"]).flatMap({ date(milliseconds: $0, now: now) }),
              let focused = boolean(object["focused"]),
              let rawLanguage = object["lang"], let rawTyped = integer(object["lastTyped"])
        else { return nil }

        var language: String?
        if !(rawLanguage is NSNull) {
            guard let name = rawLanguage as? String, matches(name, allowed: languageCharacters, maximum: 40) else { return nil }
            language = name.lowercased()
        }
        var lastTyped: Date?
        if rawTyped != 0 {
            // Typing cannot be later than the moment the file reporting it was written.
            guard let typed = date(milliseconds: rawTyped, now: now), typed <= written.addingTimeInterval(1) else { return nil }
            lastTyped = typed
        }
        return EditorHint(writer: writer, editor: editor, time: written, focused: focused, language: language, lastTyped: lastTyped)
    }

    /// Languages in which typing is sentences, not code. Anything else the editor names is code.
    private static let proseLanguages: Set<String> = [
        "markdown", "mdx", "plaintext", "latex", "restructuredtext", "asciidoc",
        "git-commit", "git-rebase", "scminput", "log",
    ]

    public static func isCodeLanguage(_ language: String) -> Bool {
        !proseLanguages.contains(language.lowercased())
    }

    /// Written recently enough to be believed.
    public func isFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(time)
        return age <= Self.freshFor && age >= -Self.clockSlack
    }

    /// What a burst typed between `burstStart` and `burstEnd` in this editor was.
    ///
    /// Nil when the hint is stale: the extension is not vouching for anything, and the app's own
    /// guess stands. With the editor in front and the extension alive, typing that landed in the
    /// document is code or prose by its language, and typing that did not land there (chat box,
    /// terminal pane, search field) is prose.
    ///
    /// A burst often ends because the person switches away, and the editor then reports itself
    /// unfocused. That report still says where the typing landed, as long as it was written after
    /// the burst's last key. It cannot say that typing landed nowhere, since another window of the
    /// same editor may have been the one in use.
    public func verdict(burstStart: Date, burstEnd: Date, now: Date) -> TypingKind? {
        guard isFresh(now: now) else { return nil }
        if let language, let lastTyped,
           lastTyped >= burstStart.addingTimeInterval(-Self.slackBeforeBurst),
           lastTyped <= burstEnd.addingTimeInterval(Self.slackAfterBurst),
           focused || time >= burstEnd {
            return Self.isCodeLanguage(language) ? .code : .prose
        }
        return focused ? .prose : nil
    }

    private static let lowercaseLetters = Set("abcdefghijklmnopqrstuvwxyz")
    private static let languageCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+#-")

    private static func matches(_ text: String, allowed: Set<Character>, maximum: Int) -> Bool {
        !text.isEmpty && text.count <= maximum && text.allSatisfy(allowed.contains)
    }

    /// Nothing from before the app existed, nothing from the future beyond clock slack.
    private static func date(milliseconds: Int, now: Date) -> Date? {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        guard date > Date(timeIntervalSince1970: 1_700_000_000), date <= now.addingTimeInterval(clockSlack) else { return nil }
        return date
    }

    /// A JSON number that is a whole number. Booleans and fractions are refused.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.intValue
    }

    /// A JSON true or false. The numbers 0 and 1 are refused.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
