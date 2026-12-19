import Foundation
import Testing
@testable import EditorCore

/// Subtitle files in a chosen language (2026-12-19, Adam: "I have an English video, completely
/// English, but I want to export a Czech subtitle to an SRT file").
@Suite struct SubtitleLanguageTests {
    /// Ten words, 1 s each with 0.5 s gaps: "w0 w1 w2." and "w3 … w9" (long enough for
    /// several cues).
    private func project() -> (Project, VideoID, [Word]) {
        var (p, vid, words) = makeSimpleProject()
        p.transcripts[0].words[2].sentenceEnd = true
        p.transcripts[0].words[9].sentenceEnd = true
        return (p, vid, words)
    }

    @Test func theSpokenLanguageComesFirst() {
        var (p, _, _) = project()
        #expect(Subtitles.spokenLanguages(project: p, video: p.videos[0]) == [.en])
        for i in 0..<3 { p.transcripts[0].words[i].language = .cs }
        #expect(Subtitles.spokenLanguages(project: p, video: p.videos[0]) == [.en, .cs])   // 7 English words, 3 Czech
    }

    @Test func sentencesAreWhatGetsTranslated() {
        let (p, _, _) = project()
        let sentences = Subtitles.sentences(project: p, video: p.videos[0])
        #expect(sentences.map(\.text) == ["w0 w1 w2", "w3 w4 w5 w6 w7 w8 w9"])
    }

    @Test func aTranslationTakesTheSpokenCuesTimes() throws {
        var (p, vid, words) = project()
        let spoken = Subtitles.cues(project: p, video: p.videos[0])
        #expect(spoken.count > 2)                   // the long sentence needs more than one cue
        let translations = ["w0 w1 w2": "Jedna dvě tři", "w3 w4 w5 w6 w7 w8 w9": "Čtyři pět šest sedm osm devět deset"]
        let czech = Subtitles.translatedCues(project: p, video: p.videos[0], translations: translations)
        #expect(czech.first?.text == "Jedna dvě tři")
        #expect(czech.map(\.time) == spoken.map(\.time))
        #expect(czech.dropFirst().map(\.text).joined(separator: " ") == "Čtyři pět šest sedm osm devět deset")

        // A sentence that isn't translated keeps its spoken words; cuts still apply.
        try p.apply(.deleteWords(vid, from: words[1].id, through: words[1].id))
        let partly = Subtitles.translatedCues(project: p, video: p.videos[0], translations: ["w3 w4 w5 w6 w7 w8 w9": "Čtyři"])
        #expect(partly.first?.text == "w0 w2")
        #expect(partly.map(\.text).contains("Čtyři"))
        #expect(!partly.map(\.text).contains(""))
    }

    @Test func theLanguagesOnOffer() {
        // The user's own languages first, then the most spoken, each once.
        #expect(SubtitleLanguage.choices(spoken: [.cs, .en]).map(\.code) == ["cs", "en", "zh", "hi", "es", "fr"])
        #expect(SubtitleLanguage.choices(spoken: [.init(rawValue: "de")]).map(\.code) == ["de", "en", "zh", "hi", "es", "fr"])
        #expect(SubtitleLanguage.choice("cs")?.spoken == .cs)
        #expect(SubtitleLanguage.choice("de")?.name == "German")
        #expect(SubtitleLanguage.choice("xx") == nil)
        #expect(SubtitleLanguage(.en).name == "English")
    }

    /// Any language, not just English and Czech (open-sourcing, 2026-12-19). Projects keep
    /// saving the bare code, so older ones open unchanged.
    @Test func anyLanguageIsAPlainCode() throws {
        let german = Language(rawValue: "de-AT")
        #expect(german.rawValue == "de" && german.tag == "DE" && german.name == "German")
        #expect(String(data: try JSONEncoder().encode([Language.cs]), encoding: .utf8) == "[\"cs\"]")
        #expect(try JSONDecoder().decode([Language].self, from: Data("[\"en\",\"ja\"]".utf8)) == [.en, Language(rawValue: "ja")])
        #expect(Language.all.contains(german) && !Language.all.contains(Language(rawValue: "xx")))
    }

    /// The recogniser's language snaps to the user's: Slovak counts as Czech for a Czech
    /// speaker, an unexpected language becomes their first one.
    @Test func theRecognisersLanguageSnapsToTheUsersLanguages() {
        let de = Language(rawValue: "de")
        #expect(Language(code: "sk", spoken: [.en, .cs]) == .cs)
        #expect(Language(code: "de", spoken: [.en, .cs]) == .en)
        #expect(Language(code: "de", spoken: [de]) == de)
        #expect(Language(code: "it", spoken: [de, .en]) == de)
    }
}
