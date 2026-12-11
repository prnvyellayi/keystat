import Foundation

/// One key-down event, as the event tap hands it to the engine.
public struct KeyInput: Sendable {
    /// Seconds on a monotonic clock. Only differences are used.
    public var uptime: TimeInterval
    /// Wall-clock time, used only to pick the day and hour bucket.
    public var wall: Date
    public var keyCode: UInt16
    /// The characters the key produced under the current layout. Empty for dead keys.
    public var characters: String
    public var command: Bool
    public var control: Bool
    public var option: Bool
    /// True when the system generated the event because a key is held down.
    public var isRepeat: Bool
    /// The keyboard the key came from: "Built-in", an external keyboard's name, or "External".
    /// Nil when it is not known.
    public var keyboard: String?

    public init(
        uptime: TimeInterval, wall: Date, keyCode: UInt16, characters: String,
        command: Bool = false, control: Bool = false, option: Bool = false, isRepeat: Bool = false,
        keyboard: String? = nil
    ) {
        self.keyboard = keyboard
        self.uptime = uptime
        self.wall = wall
        self.keyCode = keyCode
        self.characters = characters
        self.command = command
        self.control = control
        self.option = option
        self.isRepeat = isRepeat
    }
}

public enum KeyKind: Equatable, Sendable {
    /// A key that put a character in the text. Return is "\n" and Tab is "\t".
    case character(Character)
    /// Delete. `word` is true for ⌥⌫, which removes the word being typed.
    case backspace(word: Bool)
    /// Arrows, Escape, function keys, forward delete: keys that produce no character.
    case navigation
    /// Any key pressed with ⌘ or ⌃.
    case shortcut
    /// Dead keys and anything else that produced nothing.
    case ignored

    public static func classify(_ input: KeyInput) -> KeyKind {
        if input.command || input.control { return .shortcut }
        switch input.keyCode {
        case KeyCode.delete: return .backspace(word: input.option)
        case KeyCode.returnKey, KeyCode.keypadEnter: return .character("\n")
        case KeyCode.tab: return .character("\t")
        default: break
        }
        if KeyCode.navigation.contains(input.keyCode) { return .navigation }
        guard let character = input.characters.first, let scalar = character.unicodeScalars.first else {
            return .ignored
        }
        // AppKit reports function and arrow keys as private-use scalars.
        if (0xF700...0xF8FF).contains(scalar.value) { return .navigation }
        if scalar.value < 0x20 || scalar.value == 0x7F { return .navigation }
        return .character(character)
    }
}

/// Virtual key codes (layout-independent positions on an ANSI keyboard).
public enum KeyCode {
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let keypadEnter: UInt16 = 76
    public static let forwardDelete: UInt16 = 117

    /// Left, right, down, up.
    public static let arrows: Set<UInt16> = [123, 124, 125, 126]

    /// Arrows, Home, End, Page Up, Page Down, Escape, Help, forward delete, F1 to F20.
    public static let navigation: Set<UInt16> = [
        123, 124, 125, 126, 115, 119, 116, 121, 53, 114, 117,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
}
