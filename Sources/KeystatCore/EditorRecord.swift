import Foundation

/// One line written by the editor extension: what happened in one language during one minute.
///
/// The extension runs inside the editor, outside Keystat's control, and any program running as the
/// same user can write to the spool. Every line is therefore treated as untrusted input: it is
/// accepted only if it has exactly the expected shape, and it carries counts and two short labels,
/// nothing else.
public struct EditorRecord: Equatable, Sendable {
    public var writer: String
    public var sequence: Int
    /// Start of the minute.
    public var time: Date
    public var editor: String
    public var language: String
    public var typed: Int
    public var deleted: Int
    /// Characters that arrived without being typed: paste, completion, snippet, formatter, agent.
    public var other: Int
    public var undo: Int
    public var composed: Int
    public var errorsAppeared: Int
    public var errorsCleared: Int
    public var warningsAppeared: Int
    public var warningsCleared: Int

    /// A line longer than this is rejected unread.
    public static let maximumLineBytes = 1024
    /// No minute holds more than this of anything; larger numbers are forged or broken.
    public static let maximumCount = 1_000_000

    /// Parses one spool line. Returns nil for anything that is not a well-formed version 1 record.
    public static func parse(_ line: Substring, now: Date = Date()) -> EditorRecord? {
        guard line.utf8.count <= maximumLineBytes,
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              integer(object["v"]) == 1,
              let writer = object["w"] as? String, isWriterID(writer),
              let sequence = integer(object["seq"]), sequence >= 0,
              let milliseconds = integer(object["ts"]),
              let editor = object["editor"] as? String, matches(editor, allowed: lowercaseLetters, maximum: 16),
              let language = object["lang"] as? String, matches(language, allowed: languageCharacters, maximum: 40)
        else { return nil }

        let time = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        // Nothing from before the app existed, nothing from the future beyond clock slack.
        guard time > Date(timeIntervalSince1970: 1_700_000_000), time < now.addingTimeInterval(86_400) else { return nil }

        var counts: [Int] = []
        for key in ["typed", "deleted", "other", "undo", "composed", "errUp", "errDown", "warnUp", "warnDown"] {
            guard let value = integer(object[key]), (0...maximumCount).contains(value) else { return nil }
            counts.append(value)
        }
        return EditorRecord(
            writer: writer, sequence: sequence, time: time, editor: editor, language: language.lowercased(),
            typed: counts[0], deleted: counts[1], other: counts[2], undo: counts[3], composed: counts[4],
            errorsAppeared: counts[5], errorsCleared: counts[6], warningsAppeared: counts[7], warningsCleared: counts[8]
        )
    }

    private static let lowercaseLetters = Set("abcdefghijklmnopqrstuvwxyz")
    private static let languageCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+#-")
    private static let hexAndDash = Set("0123456789abcdef-")

    /// A lowercase UUID, as the extension generates.
    public static func isWriterID(_ text: String) -> Bool {
        text.count == 36 && text.allSatisfy(hexAndDash.contains) && UUID(uuidString: text) != nil
    }

    private static func matches(_ text: String, allowed: Set<Character>, maximum: Int) -> Bool {
        !text.isEmpty && text.count <= maximum && text.allSatisfy(allowed.contains)
    }

    /// A JSON number that is a whole number. Booleans and fractions are refused.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.intValue
    }
}

/// What the editor extension reported for one language over a period.
public struct EditorStat: Equatable, Sendable {
    public var language: String
    public var typed = 0
    public var deleted = 0
    public var other = 0
    public var undo = 0
    public var composed = 0
    public var errorsAppeared = 0
    public var errorsCleared = 0
    public var warningsAppeared = 0
    public var warningsCleared = 0

    public init(language: String) {
        self.language = language
    }

    /// Share of the characters that arrived in the file that you typed yourself.
    public var typedShare: Double? {
        typed + other > 0 ? Double(typed) / Double(typed + other) : nil
    }
}
