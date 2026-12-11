import AppKit
import KeystatCore

/// Clean-word check backed by the system spell checker, which runs on this Mac.
///
/// A word is known if it is valid in the checker's current language, in the regional variant of a
/// language the person has set in System Settings, or in that language's base dictionary (for English
/// the base is US, so "color" and "colour" both pass for a British user).
///
/// Two broader options were tried and let typos through: the checker's automatic mode accepts a word
/// valid in any of dozens of languages, and checking every regional variant accepts "teh" because it
/// is a word in Singapore English.
///
/// Main thread only.
public final class SpellWordChecker: WordChecker {
    private let checker = NSSpellChecker.shared
    private let tag = NSSpellChecker.uniqueSpellDocumentTag()
    public let languages: [String]

    public init(preferredLanguages: [String] = Locale.preferredLanguages) {
        let available = Set(NSSpellChecker.shared.availableLanguages)
        var chosen: [String] = []
        func add(_ language: String) {
            if available.contains(language), !chosen.contains(language) { chosen.append(language) }
        }
        // The checker's current language first, so the usual case is a single lookup.
        let primary = NSSpellChecker.shared.language()
        add(primary)
        for preferred in [primary] + preferredLanguages {
            let variant = preferred.replacingOccurrences(of: "-", with: "_")
            add(variant)
            if let base = variant.split(separator: "_").first { add(String(base)) }
        }
        languages = chosen.isEmpty ? [primary] : chosen
    }

    public func isKnownWord(_ word: String) -> Bool {
        languages.contains { language in
            checker.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil
            ).location == NSNotFound
        }
    }
}
