import Foundation

/// Whether a burst typed in a coding or terminal app was code or plain language.
public enum TypingKind: Equatable, Sendable {
    case code
    /// Sentences: a prompt to an agent, a commit message, a comment written at length.
    case prose
    /// Too little typed to tell.
    case unclear
}

/// Counts taken from one burst, enough to tell code from prose. No text is kept.
public struct TypingSignals: Equatable, Sendable {
    /// Characters typed, not counting whitespace.
    public var nonSpaceChars = 0
    /// Characters that are common in code and rare in sentences: brackets, `=`, `;`, `_` and the like.
    public var codeSymbols = 0
    /// Identifier tokens, and how many are shaped like code: snake_case, camelCase or letters mixed with digits.
    public var identifiers = 0
    public var codeIdentifiers = 0
    /// Words as a sentence would split them, and how many the dictionary knows.
    public var words = 0
    public var knownWords = 0

    public init() {}

    /// A burst needs this many words before the dictionary share is trusted.
    public static let minimumWords = 3
    /// Above this share of code symbols a burst is code. Sentences sit well under it; code well over.
    public static let codeSymbolShare = 0.06
    /// Above this share of code-shaped identifiers a burst is code.
    public static let codeIdentifierShare = 0.15
    /// Under this share of dictionary words a burst is code (commands, identifiers, paths).
    public static let knownWordShare = 0.7

    /// Characters counted as code symbols. Left out on purpose: `. , ' " ? ! : -`, which sentences use.
    public static func isCodeSymbol(_ character: Character) -> Bool {
        "{}[]()<>=;_/\\|&*+#$@^~`%".contains(character)
    }

    public var kind: TypingKind {
        let symbolShare = nonSpaceChars > 0 ? Double(codeSymbols) / Double(nonSpaceChars) : 0
        guard words >= Self.minimumWords else {
            // A short run of mostly symbols, such as closing brackets, is still clearly code.
            return nonSpaceChars >= 3 && symbolShare >= 0.25 ? .code : .unclear
        }
        if symbolShare >= Self.codeSymbolShare { return .code }
        if identifiers > 0, Double(codeIdentifiers) / Double(identifiers) >= Self.codeIdentifierShare { return .code }
        if Double(knownWords) / Double(words) < Self.knownWordShare { return .code }
        return .prose
    }
}
