import Foundation

/// One Mac's hourly aggregates as written to the sync folder, `keystat-<machine id>.json`:
///
///     {"schema": 1, "machine": "<lowercase UUID>", "label": "MacBook", "written": <Unix seconds>,
///      "rows": [[day, hour, mode, active_s, chars, deleted, words, clean_words, clean_chars, nav_keys,
///                shortcut_keys, nav_s, correction_s, iki_n, iki_sum, iki_sumsq, session_s, lines], ...]}
///
/// The folder is shared storage (iCloud Drive, a network share), so a file read from it is
/// untrusted input, like a spool line: it is accepted only if every part has exactly the expected
/// shape, and one bad row refuses the whole file. It carries counts, timings, mode ids and a short
/// label. No keys, letter pairs or apps.
public struct SyncFile: Equatable, Sendable {
    public static let schema = 1
    /// A file larger than this is refused unread. A year of heavy use is under 2 MB.
    public static let maximumBytes = 16 * 1024 * 1024
    public static let maximumRows = 200_000
    public static let maximumLabelLength = 40
    public static let defaultLabel = "Mac"
    /// No hour holds more than this of any count; larger numbers are forged or broken.
    public static let maximumCount = 1_000_000

    public var machine: String
    public var label: String
    public var written: Date
    public var rows: [(key: HourKey, totals: Totals)]

    public init(machine: String, label: String, written: Date, rows: [(key: HourKey, totals: Totals)]) {
        self.machine = machine
        self.label = label
        self.written = written
        self.rows = rows
    }

    public static func == (a: SyncFile, b: SyncFile) -> Bool {
        a.machine == b.machine && a.label == b.label && a.written == b.written
            && a.rows.count == b.rows.count && zip(a.rows, b.rows).allSatisfy { $0.key == $1.key && $0.totals == $1.totals }
    }

    public static func fileName(machine: String) -> String { "keystat-\(machine).json" }

    /// The machine id a file name claims, or nil when the name is not a sync file's.
    public static func machine(fromFileName name: String) -> String? {
        guard name.hasPrefix("keystat-"), name.hasSuffix(".json") else { return nil }
        let id = String(name.dropFirst("keystat-".count).dropLast(".json".count))
        return isMachineID(id) ? id : nil
    }

    public static func newMachineID() -> String { UUID().uuidString.lowercased() }

    private static let hexAndDash = Set("0123456789abcdef-")
    private static let modeCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-")

    /// A lowercase UUID.
    public static func isMachineID(_ text: String) -> Bool {
        text.count == 36 && text.allSatisfy(hexAndDash.contains) && UUID(uuidString: text) != nil
    }

    /// A label as a person would type it: 1 to 40 characters, none of them control characters or
    /// line breaks. Returns the trimmed label, or nil.
    public static func cleanLabel(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maximumLabelLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
        else { return nil }
        return trimmed
    }

    // MARK: - Writing

    public func encoded() throws -> Data {
        let rows: [[Any]] = self.rows.map { row in
            let t = row.totals
            return [
                row.key.day, row.key.hour, row.key.modeID, t.activeSeconds, t.chars, t.deleted, t.words, t.cleanWords,
                t.cleanChars, t.navKeys, t.shortcutKeys, t.navSeconds, t.correctionSeconds, t.ikiCount, t.ikiSum,
                t.ikiSumSq, t.sessionSeconds, t.lines,
            ]
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema": Self.schema, "machine": machine, "label": label,
            "written": written.timeIntervalSince1970.rounded(), "rows": rows,
        ] as [String: Any], options: [.sortedKeys])
    }

    // MARK: - Reading

    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case tooLarge
        case notJSON
        case wrongSchema
        case badMachine
        /// The id inside the file is not the one in its name.
        case machineMismatch
        case badLabel
        case badHeader
        case tooManyRows
        case badRow(Int)
        case duplicateRow(Int)

        public var description: String {
            switch self {
            case .tooLarge: return "larger than \(SyncFile.maximumBytes / 1024 / 1024) MB"
            case .notJSON: return "not a JSON object"
            case .wrongSchema: return "not schema version \(SyncFile.schema)"
            case .badMachine: return "its machine id is not a lowercase UUID"
            case .machineMismatch: return "its machine id does not match its file name"
            case .badLabel: return "its label is missing, too long or has control characters"
            case .badHeader: return "a header field is missing or has the wrong type"
            case .tooManyRows: return "more than \(SyncFile.maximumRows) rows"
            case .badRow(let index): return "row \(index) is not a valid hourly row"
            case .duplicateRow(let index): return "row \(index) repeats an earlier day, hour and mode"
            }
        }
    }

    /// Parses a file from the sync folder. `expectedMachine` is the id its name claims.
    public static func parse(_ data: Data, expectedMachine: String, now: Date = Date()) throws -> SyncFile {
        guard data.count <= maximumBytes else { throw Refusal.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Refusal.notJSON }
        guard Set(object.keys) == ["schema", "machine", "label", "written", "rows"] else { throw Refusal.badHeader }
        guard integer(object["schema"]) == schema else { throw Refusal.wrongSchema }
        guard let machine = object["machine"] as? String, isMachineID(machine) else { throw Refusal.badMachine }
        guard machine == expectedMachine else { throw Refusal.machineMismatch }
        guard let rawLabel = object["label"] as? String, let label = cleanLabel(rawLabel), label == rawLabel else { throw Refusal.badLabel }
        // Nothing from before the app existed, nothing from the future beyond clock slack.
        guard let written = integer(object["written"]), written > 1_700_000_000,
              Double(written) < now.timeIntervalSince1970 + 86_400,
              let rawRows = object["rows"] as? [Any] else { throw Refusal.badHeader }
        guard rawRows.count <= maximumRows else { throw Refusal.tooManyRows }

        let latestDay = DayClock(calendar: utc).day(now.addingTimeInterval(2 * 86_400))
        var rows: [(key: HourKey, totals: Totals)] = []
        rows.reserveCapacity(rawRows.count)
        var seen = Set<HourKey>()
        for (index, raw) in rawRows.enumerated() {
            guard let row = Self.row(raw, latestDay: latestDay) else { throw Refusal.badRow(index) }
            guard seen.insert(row.key).inserted else { throw Refusal.duplicateRow(index) }
            rows.append(row)
        }
        return SyncFile(machine: machine, label: label, written: Date(timeIntervalSince1970: Double(written)), rows: rows)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// A real calendar day written `yyyy-MM-dd`, from 2023 on and not in the future.
    static func isDay(_ text: String, latest: String) -> Bool {
        let digits = Array(text.utf8)
        guard digits.count == 10, digits[4] == UInt8(ascii: "-"), digits[7] == UInt8(ascii: "-"),
              digits.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0.element) }),
              text >= "2023-01-01", text <= latest,
              let date = DayClock(calendar: utc).date(fromDay: text) else { return false }
        // `Calendar` rolls 2026-02-31 over into March; a real day comes back unchanged.
        return DayClock(calendar: utc).day(date) == text
    }

    private static func row(_ raw: Any, latestDay: String) -> (key: HourKey, totals: Totals)? {
        guard let values = raw as? [Any], values.count == 18,
              let day = values[0] as? String, isDay(day, latest: latestDay),
              let hour = integer(values[1]), (0...23).contains(hour),
              let mode = values[2] as? String, !mode.isEmpty, mode.count <= 40, mode.allSatisfy(modeCharacters.contains)
        else { return nil }

        func count(_ index: Int) -> Int? {
            guard let value = integer(values[index]), (0...maximumCount).contains(value) else { return nil }
            return value
        }
        func seconds(_ index: Int, atMost limit: Double) -> Double? {
            guard let value = number(values[index]), value >= 0, value <= limit else { return nil }
            return value
        }
        // An hour cannot hold much more than an hour of anything. The slack is for a gap that began
        // in the hour before: it is filed under the hour of the key that ends it.
        let hourLimit = 4200.0
        var t = Totals()
        guard let active = seconds(3, atMost: hourLimit), let chars = count(4), let deleted = count(5),
              let words = count(6), let cleanWords = count(7), let cleanChars = count(8),
              let navKeys = count(9), let shortcutKeys = count(10),
              let nav = seconds(11, atMost: hourLimit), let correction = seconds(12, atMost: hourLimit),
              let ikiCount = count(13), let ikiSum = seconds(14, atMost: hourLimit),
              let ikiSumSq = seconds(15, atMost: hourLimit * hourLimit),
              let session = seconds(16, atMost: hourLimit), let lines = count(17)
        else { return nil }
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = words
        t.cleanWords = cleanWords
        t.cleanChars = cleanChars
        t.navKeys = navKeys
        t.shortcutKeys = shortcutKeys
        t.navSeconds = nav
        t.correctionSeconds = correction
        t.ikiCount = ikiCount
        t.ikiSum = ikiSum
        t.ikiSumSq = ikiSumSq
        t.sessionSeconds = session
        t.lines = lines
        return (HourKey(day: day, hour: hour, modeID: mode), t)
    }

    /// A JSON number that is finite. Booleans and strings are refused.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A JSON number that is a whole number. Booleans and fractions are refused.
    private static func integer(_ value: Any?) -> Int? {
        guard let double = number(value), double == double.rounded(), abs(double) < 1e15 else { return nil }
        return Int(double)
    }
}
