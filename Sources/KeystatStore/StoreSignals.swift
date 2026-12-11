import Foundation
import KeystatCore

/// Typing on one keyboard with one layout, summed over a period.
public struct KeyboardStatRow: Equatable, Sendable {
    public var keyboard: String
    /// The layout's identifier.
    public var layout: String
    public var layoutName: String
    /// Only active seconds, characters, deleted, words, clean words, clean characters and lines are filled in.
    public var totals: Totals
}

extension Store {
    // MARK: - Keyboards and layouts

    /// Adds per-keyboard totals to what is stored. Called inside the transaction of `save`.
    func saveKeyboards(_ keyboards: [KeyboardStatKey: Totals]) throws {
        for (key, t) in keyboards {
            try db.run("""
            INSERT INTO keyboard_stats(day, keyboard, layout, layout_name, active_s, chars, deleted, words,
                clean_words, clean_chars, lines)
            VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(day, keyboard, layout) DO UPDATE SET
                layout_name = excluded.layout_name,
                active_s = active_s + excluded.active_s, chars = chars + excluded.chars,
                deleted = deleted + excluded.deleted, words = words + excluded.words,
                clean_words = clean_words + excluded.clean_words,
                clean_chars = clean_chars + excluded.clean_chars, lines = lines + excluded.lines
            """, [
                .text(key.day), .text(key.keyboard), .text(key.layout), .text(key.layoutName),
                .double(t.activeSeconds), .int(t.chars), .int(t.deleted), .int(t.words),
                .int(t.cleanWords), .int(t.cleanChars), .int(t.lines),
            ])
        }
    }

    /// Per keyboard and layout, longest active time first. The name shown for a layout is the one
    /// saved on its latest day.
    public func keyboardStats(in range: DayRange) throws -> [KeyboardStatRow] {
        try db.query("""
        SELECT keyboard, layout,
            (SELECT k2.layout_name FROM keyboard_stats k2 WHERE k2.keyboard = k.keyboard AND k2.layout = k.layout
             AND k2.day BETWEEN ?1 AND ?2 ORDER BY k2.day DESC LIMIT 1),
            SUM(active_s), SUM(chars), SUM(deleted), SUM(words), SUM(clean_words), SUM(clean_chars), SUM(lines)
        FROM keyboard_stats k WHERE day BETWEEN ?1 AND ?2
        GROUP BY keyboard, layout ORDER BY SUM(active_s) DESC, keyboard, layout
        """, [.text(range.from), .text(range.to)]) { row in
            var t = Totals()
            t.activeSeconds = row.double(3)
            t.chars = row.int(4)
            t.deleted = row.int(5)
            t.words = row.int(6)
            t.cleanWords = row.int(7)
            t.cleanChars = row.int(8)
            t.lines = row.int(9)
            let name = row.text(2)
            return KeyboardStatRow(keyboard: row.text(0), layout: row.text(1), layoutName: name.isEmpty ? row.text(1) : name, totals: t)
        }
    }

    /// The keyboard type of the Mac's own keyboard, as last learned from key events. A number
    /// macOS gives each kind of keyboard; it says nothing about what was typed.
    public func builtInKeyboardType() throws -> Int? {
        guard let data = try value("builtin_keyboard_type") else { return nil }
        return try JSONDecoder().decode(Int.self, from: data)
    }

    public func setBuiltInKeyboardType(_ type: Int) throws {
        try setValue("builtin_keyboard_type", type)
    }
}

extension Store {
    // MARK: - Weekly report notification

    /// The week, named by its Monday, the weekly report's notification was last posted for.
    public func weeklyReportNotifiedWeek() throws -> String? {
        guard let data = try value("weekly_report_notified") else { return nil }
        return try JSONDecoder().decode(String.self, from: data)
    }

    public func setWeeklyReportNotifiedWeek(_ week: String) throws {
        try setValue("weekly_report_notified", week)
    }
}
