import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Translated subtitle files on export (2026-12-19, Adam: "I have an English video, completely
/// English, but I want to export a Czech subtitle to an SRT file").
@MainActor
struct SubtitleLanguageAppTests {
    private let czech = SubtitleLanguage(.cs)

    /// An English-only video doesn't offer English again; a mixed one offers every language.
    @Test func theSpokenLanguageIsntOfferedAgain() {
        let mine: [Language] = [.en, .cs]
        #expect(!ExportPanel.offered(spoken: [.en], mine: mine).contains { $0.code == "en" })
        #expect(ExportPanel.offered(spoken: [.en], mine: mine).first?.code == "cs")
        #expect(ExportPanel.offered(spoken: [.en, .cs], mine: mine).count == SubtitleLanguage.choices(spoken: mine).count)
        // A language ticked from "Other language…" stays on offer.
        #expect(ExportPanel.offered(spoken: [.en], mine: mine, ticked: "cs,ja").last?.code == "ja")
    }

    /// Only sentences with no translation yet go to Claude, and not those already spoken in
    /// the language (the Czech parts of a mixed video, for Czech subtitles).
    @Test func onlyNewSentencesAreTranslated() {
        let sentences = [CaptionSentence(text: "Hello there.", language: .en),
                         CaptionSentence(text: "Ahoj.", language: .cs),
                         CaptionSentence(text: "New sentence.", language: .en)]
        let missing = SubtitleTranslations.missing(sentences, known: ["Hello there.": "Ahoj tam."], language: czech)
        #expect(missing.map(\.text) == ["New sentence."])
    }

    /// Saved translations make the file without asking Claude (no API key needed); a missing
    /// one without a key is an error the export reports.
    @Test func savedTranslationsNeedNoKey() async throws {
        let package = FileManager.default.temporaryDirectory.appending(path: "subs-\(UUID())")
        defer { try? FileManager.default.removeItem(at: package) }
        let session = sampleSession()
        let project = session.project, video = session.video
        let sentences = Subtitles.sentences(project: project, video: video)
        #expect(!sentences.isEmpty)
        let all = Dictionary(uniqueKeysWithValues: sentences.map { ($0.text, "CZ " + $0.text) })
        SubtitleTranslations.save(all, package: package, code: "cs")
        #expect(SubtitleTranslations.load(package: package, code: "cs") == all)

        let files = try await SubtitleTranslations.files(project: project, video: video, package: package,
                                                         languages: [czech], apiKey: nil)
        #expect(files["cs"]?.contains("CZ ") == true)

        let spanish = try #require(SubtitleLanguage.choice("es"))
        await #expect(throws: Translator.Failure.self) {
            _ = try await SubtitleTranslations.files(project: project, video: video, package: package,
                                                     languages: [spanish], apiKey: nil)
        }
    }

    /// The agent's export_video takes subtitle_languages, and refuses one it can't do.
    @Test func exportVideoRefusesAnUnknownLanguage() async {
        let session = sampleSession()
        let refused = await refusal(session, "export_video", ["subtitle_languages": ["xx"]])
        #expect(refused?.contains("xx isn't a language code") == true)
        #expect(refused?.contains("cs (Czech)") == true)
        #expect(AgentTools.tool("export_video") != nil)
    }
}
