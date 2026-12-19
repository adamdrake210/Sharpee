import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The CS / EN tags (which way subtitles translate). Regressions from "ai language learning"
/// (2026-12-15): an English question to ChatGPT was tagged Czech, so its Czech subtitles showed
/// the English words; and a corrected word left a sentence untranslated in English subtitles.
@MainActor
@Suite struct LanguageTagTests {
    @Test func aFewCzechLookingWordsDontMakeASentenceCzech() {
        // As whisper first heard it: one string was 96% "Czech" to Apple's recogniser.
        #expect(Transcriber.sentenceLanguage("Hej Čači PT, can you speak to me in Czech and judge my current Czech level, whether it's A1, A2, B1, B2, C1 or C2?") == .en)
        #expect(Transcriber.sentenceLanguage("Ahoj, tady je Petr.") == .cs)
        #expect(Transcriber.sentenceLanguage("Jasne, poďme na to.") == .cs)
        #expect(Transcriber.sentenceLanguage("So the first thing I want to do is get it to judge my current Czech level.") == .en)
    }

    @Test func tooShortToTellKeepsThePreviousLanguage() {
        #expect(Transcriber.sentenceLanguage("A.I.") == nil)       // was 78% "Czech"
        #expect(Transcriber.sentenceLanguage("OK.") == nil)
    }

    /// The first sentence of the sample whose words are all `language`, with enough letters to tell.
    private func sentence(_ session: EditorSession, _ language: Language) throws -> (transcript: Int, words: [Word]) {
        for (t, transcript) in session.project.transcripts.enumerated() {
            var i = 0
            while i < transcript.words.count {
                let range = EditorSession.sentence(around: i, in: transcript.words)
                let words = Array(transcript.words[range])
                if words.count >= 5, words.allSatisfy({ $0.language == language }),
                   Transcriber.sentenceLanguage(words.map(\.text).joined(separator: " ")) == language { return (t, words) }
                i = range.upperBound + 1
            }
        }
        throw CancellationError()
    }

    private func languages(_ session: EditorSession, _ words: [Word]) -> Set<Language> {
        Set(words.compactMap { w in session.project.transcripts.lazy.compactMap { $0.words.first { $0.id == w.id } }.first?.language })
    }

    @Test func correctingAWordChecksItsSentenceAgain() throws {
        let session = sampleSession()
        let (_, words) = try sentence(session, .en)
        // Mis-tagged as Czech (as the transcriber did with whisper's first spelling).
        session.perform(.setLanguage(from: words.first!.id, through: words.last!.id, .cs), label: "Mis-tag")
        session.correct(words[1].id, to: words[1].text)
        #expect(languages(session, words) == [.en])
        session.undo()                                              // one step with the correction
        #expect(languages(session, words) == [.cs])
    }

    @Test func clickingATagSwitchesItsStretch() throws {
        let session = sampleSession()
        let (_, words) = try sentence(session, .cs)
        session.switchLanguage(of: words.map(\.id), from: .cs)
        #expect(languages(session, words) == [.en])
        #expect(session.editor.undoLabel == "Mark as English")
        session.undo()
        #expect(languages(session, words) == [.cs])
    }

    @Test func detectLanguagesAgainFixesMistakes() throws {
        let session = sampleSession()
        let (_, words) = try sentence(session, .en)
        session.perform(.setLanguage(from: words.first!.id, through: words.last!.id, .cs), label: "Mis-tag")
        #expect(session.detectLanguagesAgain() >= words.count)
        #expect(languages(session, words) == [.en])
        #expect(session.detectLanguagesAgain() == 0)               // nothing left to change
    }

    /// A sentence that lost its translation (here: one typed translation, the rest missing)
    /// is sent off by itself after an edit, and one that comes back empty isn't sent again.
    @Test func changedSentencesTranslateByThemselvesOnce() async throws {
        let defaults = UserDefaults.app
        defaults.set("https://stub.test/claude", forKey: "AssistantURL")
        defer { defaults.removeObject(forKey: "AssistantURL") }
        // Claude answers with empty translations (as if it skipped them all).
        let empty = (1...300).map { ["number": $0, "text": ""] as [String: Any] }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["translations": empty]), as: UTF8.self)
        StubServer.answers = ["/claude": try JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": text]], "stop_reason": "end_turn",
            "usage": ["input_tokens": 100, "output_tokens": 50]])]
        URLProtocol.registerClass(StubServer.self)
        defer { URLProtocol.unregisterClass(StubServer.self) }
        // (Other suites share StubServer and run alongside, so this checks the session's own
        // record of what it sent rather than counting the server's requests.)

        let session = sampleSession()
        session.addCaptionsToWholeVideo(translateTo: .cs)          // translates at once
        #expect(await waitUntil(5) { session.translating.isEmpty && session.translationTasks.isEmpty })
        let id = try #require(session.video.layers.flatMap(\.items).first { if case .captions(let c) = $0.content { c.translateTo == .cs } else { false } }?.id)
        let item = try #require(session.video.item(id)?.item)
        guard case .captions(let c) = item.content else { Issue.record("not captions"); return }
        let missing = CaptionCues.untranslated(item: item, captions: c, resolved: session.resolved, project: session.project)
        let first = try #require(missing.first)
        #expect(session.autoTranslated[id] == nil)                  // not translated before: nothing automatic

        // Now it has a translation, and other sentences are missing theirs: sent by themselves.
        session.setTranslation(id, spoken: first.text, to: "Přeloženo.")
        session.translateChangedSubtitles(after: .zero)
        #expect(await waitUntil(5) { session.autoTranslated[id] != nil })
        #expect(session.autoTranslated[id] == Set(missing.dropFirst().map(\.text)))
        #expect(await waitUntil(5) { session.translationTasks.isEmpty })

        // They came back empty: another edit doesn't send them again.
        session.setTranslation(id, spoken: first.text, to: "Přeloženo znovu.")
        session.translateChangedSubtitles(after: .zero)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.translationTasks.isEmpty && session.translating.isEmpty)
    }
}
