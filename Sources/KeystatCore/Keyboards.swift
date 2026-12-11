import Foundation

/// A keyboard layout as macOS names it: `com.apple.keylayout.US` and "U.S.".
public struct InputLayout: Equatable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What typing totals per keyboard are filed under.
public struct KeyboardStatKey: Hashable, Sendable {
    /// Filed under when the keyboard or the layout is not known.
    public static let unknownKeyboard = "Unknown"
    public static let unknownLayoutID = "unknown"
    public static let unknownLayoutName = "Unknown"

    public var day: String
    /// "Built-in", an external keyboard's product name, "External" or "Unknown".
    public var keyboard: String
    /// The layout's identifier.
    public var layout: String
    /// The layout's name, for display.
    public var layoutName: String

    public init(day: String, keyboard: String?, layout: InputLayout?) {
        self.day = day
        self.keyboard = keyboard ?? Self.unknownKeyboard
        self.layout = layout?.id ?? Self.unknownLayoutID
        self.layoutName = layout?.name ?? Self.unknownLayoutName
    }
}

/// A keyboard the system lists as attached.
public struct AttachedKeyboard: Equatable, Sendable {
    /// The product name the device reports, if any.
    public var name: String?
    /// True for the Mac's own keyboard.
    public var builtIn: Bool

    public init(name: String?, builtIn: Bool) {
        self.name = name
        self.builtIn = builtIn
    }
}

/// Names the keyboard a key came from.
///
/// A key event does not say which device sent it. It carries a keyboard type, a number macOS gives
/// each kind of keyboard, and the system lists the keyboards attached. The rule:
///
/// 1. No external keyboard attached: "Built-in" if the Mac has its own keyboard, otherwise unknown.
///    The event's type is remembered as the built-in keyboard's type.
/// 2. No built-in keyboard (a desktop Mac): the external keyboard.
/// 3. Both attached: "Built-in" when the event's type is the remembered built-in type, otherwise
///    the external keyboard. Unknown while no built-in type has been remembered yet.
///
/// "The external keyboard" is its product name when exactly one is attached, otherwise "External".
///
/// Limits: an external keyboard of the same type as the built-in one is taken for the built-in
/// one under rule 3, and a device that only claims to be a keyboard (some mouse receivers do)
/// counts as an external keyboard.
public struct KeyboardLabeler: Equatable, Sendable {
    public static let builtIn = "Built-in"
    public static let external = "External"
    /// Product names come from the device; longer ones are cut to this many characters.
    public static let maximumNameLength = 48

    /// The keyboard type seen on key events while only the built-in keyboard was attached.
    public var builtInType: Int?

    public init(builtInType: Int? = nil) {
        self.builtInType = builtInType
    }

    /// A device's product name made safe to store and print, or nil when nothing usable is left.
    public static func cleanName(_ name: String?) -> String? {
        guard let name else { return nil }
        let kept = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let trimmed = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maximumNameLength))
    }

    /// The label for a key event of keyboard type `eventType`, or nil when it cannot be told.
    public mutating func label(eventType: Int, attached: [AttachedKeyboard]) -> String? {
        let externals = attached.filter { !$0.builtIn }
        let hasBuiltIn = attached.contains { $0.builtIn }
        let externalLabel = externals.count == 1 ? (Self.cleanName(externals[0].name) ?? Self.external) : Self.external

        if externals.isEmpty {
            guard hasBuiltIn else { return nil }
            builtInType = eventType
            return Self.builtIn
        }
        guard hasBuiltIn else { return externalLabel }
        guard let builtInType else { return nil }
        return eventType == builtInType ? Self.builtIn : externalLabel
    }
}
