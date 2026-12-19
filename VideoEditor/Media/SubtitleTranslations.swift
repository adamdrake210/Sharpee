import Foundation
import EditorCore

/// Subtitle files in other languages, translated by Claude while the video exports
/// (2026-12-19: an English video with a Czech .cs.srt).
///
/// Translations are kept in the project (`cache/subtitles/<code>.json`: spoken sentence →
/// translation), so exporting again only translates sentences that are new or changed.
/// Translated captions in the video count too: their sentences aren't translated again.
nonisolated enum SubtitleTranslations {
    static func cacheURL(package: URL, code: String) -> URL {
        package.appending(path: "cache/subtitles/\(code).json")
    }

    static func load(package: URL, code: String) -> [String: String] {
        guard let data = try? Data(contentsOf: cacheURL(package: package, code: code)),
              let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return saved
    }

    static func save(_ translations: [String: String], package: URL, code: String) {
        let url = cacheURL(package: package, code: code)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(translations) { try? data.write(to: url, options: .atomic) }
    }

    /// The languages the video has translated captions in (their subtitle files come for free).
    static func captionLanguages(of video: Video) -> Set<String> {
        Set(video.layers.flatMap(\.items).compactMap { item -> String? in
            if case .captions(let c) = item.content { return c.translateTo?.rawValue }
            return nil
        })
    }

    /// Translations already known for `language`: the saved ones, plus those of the video's
    /// captions translated into it.
    static func known(project: Project, video: Video, package: URL?, language: SubtitleLanguage) -> [String: String] {
        var known = package.map { load(package: $0, code: language.code) } ?? [:]
        for item in video.layers.flatMap(\.items) {
            if case .captions(let c) = item.content, c.translateTo?.rawValue == language.code {
                known.merge(c.translations) { saved, _ in saved }
            }
        }
        return known
    }

    /// The sentences that still need translating into `language`. A sentence already spoken in
    /// it (e.g. the English parts of a mixed video, for English subtitles) stays as it is.
    static func missing(_ sentences: [CaptionSentence], known: [String: String], language: SubtitleLanguage) -> [CaptionSentence] {
        sentences.filter { known[$0.text] == nil && $0.language != language.spoken }
    }

    /// Makes the subtitle file (SRT text) for each language, translating what's missing with
    /// Claude and saving the translations. Throws if a translation is needed and fails (e.g.
    /// no API key).
    static func files(project: Project, video: Video, package: URL?, languages: [SubtitleLanguage],
                      apiKey: String?) async throws -> [String: String] {
        let sentences = Subtitles.sentences(project: project, video: video)
        var files: [String: String] = [:]
        for language in languages {
            var translations = known(project: project, video: video, package: package, language: language)
            let missing = missing(sentences, known: translations, language: language)
            if !missing.isEmpty {
                guard let apiKey else { throw Translator.Failure.noKey }
                let result = try await Translator(apiKey: apiKey).translate(missing, intoNamed: language.name)
                translations.merge(result.translations) { _, new in new }
                if let package { save(translations, package: package, code: language.code) }
            }
            // Sentences in the target language already: as spoken.
            for s in sentences where s.language == language.spoken && translations[s.text] == nil {
                translations[s.text] = s.text
            }
            files[language.code] = Subtitles.srt(Subtitles.translatedCues(project: project, video: video, translations: translations))
        }
        return files
    }
}
