import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Any spoken language, not only English and Czech (open-sourcing, 2026-12-19): the user's
/// languages are a setting, and transcription, the language tags and subtitles follow it.
@MainActor
@Suite(.serialized) struct SpokenLanguagesTests {
    private let de = Language(rawValue: "de"), fr = Language(rawValue: "fr")

    @Test func theSettingIsALIstOfCodes() {
        #expect(SpokenLanguages.parse("en,cs") == [.en, .cs])
        #expect(SpokenLanguages.parse("de, xx,de") == [de])
        #expect(SpokenLanguages.parse("") == nil && SpokenLanguages.parse("xx") == nil)
        #expect(!SpokenLanguages.fromMac.isEmpty)
    }

    /// whisper is told the language that isn't English (it still writes English as English),
    /// else the only one.
    @Test func whisperIsToldTheOtherLanguage() {
        #expect(SpokenLanguages.whisperLanguage([.en, .cs]) == .cs)
        #expect(SpokenLanguages.whisperLanguage([.cs, .en]) == .cs)
        #expect(SpokenLanguages.whisperLanguage([.en]) == .en)
        #expect(SpokenLanguages.whisperLanguage([de]) == de)
    }

    /// A sentence is matched among the user's languages; with only one, it's that one.
    @Test func sentencesAreRecognisedAmongTheUsersLanguages() {
        #expect(Transcriber.sentenceLanguage("Ich habe heute keine Zeit, weil ich arbeiten muss.", among: [de, .en]) == de)
        #expect(Transcriber.sentenceLanguage("I don't have time today because I have to work.", among: [de, .en]) == .en)
        #expect(Transcriber.sentenceLanguage("Je n'ai pas le temps aujourd'hui.", among: [fr, de]) == fr)
        #expect(Transcriber.sentenceLanguage("OK.", among: [de]) == de)
    }

    /// A click on a tag goes to the user's next language, and its name labels the undo.
    @Test func aTagClickGoesToTheNextLanguage() {
        #expect(SpokenLanguages.next(after: .en, in: [.en, .cs]) == .cs)
        #expect(SpokenLanguages.next(after: .cs, in: [.en, .cs]) == .en)
        #expect(SpokenLanguages.next(after: de, in: [.en, .cs]) == .en)

        let session = sampleSession()
        let words = session.project.transcripts[0].words.prefix(3).map(\.id)
        let before = session.project.transcripts[0].words[0].language
        session.switchLanguage(of: words, from: before, spoken: [before, de])
        #expect(session.project.transcripts[0].words[0].language == de)
        #expect(session.editor.undoLabel == "Mark as German")
    }

    /// The subtitle menus offer the user's languages and English.
    @Test func subtitleMenusFollowTheSetting() {
        #expect(SpokenLanguages.subtitleLanguages([.en, .cs]) == [.en, .cs])
        #expect(SpokenLanguages.subtitleLanguages([de]) == [de, .en])
    }

    /// The Claude model is a setting; Haiku gets no refusal fallback (the API refuses it there).
    @Test func theClaudeModelIsASetting() {
        defer { UserDefaults.app.removeObject(forKey: AssistantClient.modelKey) }
        #expect(AssistantClient.model == "claude-opus-5-5")
        #expect(AssistantClient.fallbackFields["fallbacks"] as? String == "default")
        UserDefaults.app.set(AssistantClient.Model.haiku.rawValue, forKey: AssistantClient.modelKey)
        #expect(AssistantClient.model == "claude-haiku-5-5")
        #expect(AssistantClient.fallbackFields.isEmpty && AssistantClient.fallbackBeta == nil)
        #expect(AssistantClient.price.input == 0.1)
        let body = BrollChooser.body([], shot: "a dog", said: "my dog", portrait: false)
        #expect(body["model"] as? String == "claude-haiku-5-5" && body["fallbacks"] == nil)
    }
}
