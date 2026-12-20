import Foundation

/// Keep presentation strings independent of device identifiers, paths and MIDI data.
/// The language is selected once at launch; restart after changing macOS language.
enum L10n {
    enum Language: Equatable, Sendable { case japanese, english }

    static func language(for preferredLanguages: [String]) -> Language {
        guard let preferred = preferredLanguages.first else { return .english }
        let normalized = preferred.lowercased().replacingOccurrences(of: "_", with: "-")
        return normalized == "ja" || normalized.hasPrefix("ja-") ? .japanese : .english
    }

    static let current: Language = {
        let appPreferences = UserDefaults.standard.stringArray(forKey: "AppleLanguages")
        let preferred = appPreferences.flatMap { $0.isEmpty ? nil : $0 } ?? Locale.preferredLanguages
        return language(for: preferred)
    }()

    static func text(_ japanese: @autoclosure () -> String, _ english: @autoclosure () -> String,
                     language: Language = L10n.current) -> String {
        switch language {
        case .japanese: japanese()
        case .english: english()
        }
    }
}
