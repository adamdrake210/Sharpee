import EditorCore
import Foundation

/// The languages the user speaks in their videos (Settings ▸ General ▸ Languages you speak).
/// Transcription listens for these, a click on a language tag (EN, CS…) switches between them,
/// and subtitles offer them first. One language is the usual case; two lets a video mix them
/// sentence by sentence.
///
/// Saved as codes ("en,cs"). Until the user picks, it's the first two languages of the Mac
/// (System Settings ▸ General ▸ Language & Region).
nonisolated enum SpokenLanguages {
    static let key = "SpokenLanguages"

    static var current: [Language] {
        get { parse(UserDefaults.app.string(forKey: key)) ?? fromMac }
        set { UserDefaults.app.set(newValue.map(\.rawValue).joined(separator: ","), forKey: key) }
    }

    /// "en,cs" → English, Czech. Nil when there's no real language in it.
    static func parse(_ codes: String?) -> [Language]? {
        let list = Language.unique((codes ?? "").split(separator: ",").map { Language(rawValue: String($0)) }.filter(\.isKnown))
        return list.isEmpty ? nil : list
    }

    /// The Mac's first two languages, e.g. ["en-CZ", "cs-CZ"] → English, Czech.
    static var fromMac: [Language] {
        let mac = Language.unique(Locale.preferredLanguages.map(Language.init(rawValue:)).filter(\.isKnown))
        return mac.isEmpty ? [.en] : Array(mac.prefix(2))
    }

    /// The language whisper is told to write in. With English and another language it's the
    /// other one: told e.g. "Czech", whisper still writes English speech in English, while
    /// told "English" it translates the other language into English (see `runWhisper`).
    static func whisperLanguage(_ spoken: [Language]) -> Language {
        spoken.first { $0 != .en } ?? spoken.first ?? .en
    }

    /// The language a click on a language tag switches to: the next of the user's languages
    /// (with two, simply the other one).
    static func next(after language: Language, in spoken: [Language]) -> Language {
        guard let i = spoken.firstIndex(of: language) else { return spoken.first ?? language }
        return spoken[(i + 1) % spoken.count]
    }
}

extension SpokenLanguages {
    /// The languages the subtitle menus offer to translate into: the user's own, and English.
    static func subtitleLanguages(_ spoken: [Language] = current) -> [Language] {
        Language.unique(spoken + [.en])
    }
}
