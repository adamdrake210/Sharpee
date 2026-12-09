import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The teleprompter (REC-011): the script kept with the project, scrolling steadily or by
/// voice, moving by sentence, and the agent's get_script / set_script.
@MainActor
@Suite struct TeleprompterTests {
    let text = "Hello and welcome back. Today we look at Czech.\n\nIt is hard. Very hard."

    @Test func theScriptIsKeptWithTheProject() throws {
        let session = try savedSession(Project.empty(name: "Script"))
        defer { removeProject(session) }
        let package = try #require(session.packageURL)

        let prompter = Teleprompter()
        prompter.attach(to: package)
        #expect(prompter.isEmpty)
        prompter.setText(text)

        // Another prompter (the app opened again) reads it back.
        let again = Teleprompter()
        again.attach(to: package)
        #expect(again.text == text)
        #expect(again.script.chunks.count == 4)
    }

    @Test func scrollsSteadilyOnlyWhileRecording() {
        let prompter = Teleprompter()
        prompter.setText(text, save: false)
        prompter.pace = .steady
        prompter.wordsPerMinute = 120                    // two words a second
        prompter.tick(seconds: 1, recording: false)
        #expect(prompter.position == 0)
        prompter.tick(seconds: 1, recording: true)
        #expect(prompter.position == 2)
        // … and stops at the end.
        for _ in 0..<20 { prompter.tick(seconds: 1, recording: true) }
        #expect(prompter.atEnd)
        prompter.pace = .voice
    }

    @Test func movesBySentence() {
        let prompter = Teleprompter()
        prompter.setText(text, save: false)
        prompter.nudge(1)
        #expect(prompter.position == 4)                  // "Today"
        prompter.nudge(1)
        #expect(prompter.position == 9)                  // "It"
        prompter.position = 10                           // partway through "It is hard."
        prompter.nudge(-1)
        #expect(prompter.position == 9)                  // back to its start first
        prompter.nudge(-1)
        #expect(prompter.position == 4)
        prompter.jump(toChunk: 3)
        #expect(prompter.position == 12)
        prompter.backToStart()
        #expect(prompter.position == 0)
    }

    @Test func followsWhatItHears() {
        let prompter = Teleprompter()
        prompter.setText(text, save: false)
        prompter.pace = .voice
        prompter.heard(["Hello", "and", "welcome"])
        #expect(prompter.position == 3)
        // A nudge sticks: the same words heard again don't pull it back.
        prompter.nudge(1)
        prompter.heard(["Hello", "and", "welcome"])
        #expect(prompter.position == 4)
        // Scrolling steadily ignores the voice.
        prompter.pace = .steady
        prompter.heard(["Hello", "and", "welcome", "back", "Today", "we"])
        #expect(prompter.position == 4)
        prompter.pace = .voice
    }

    @Test func listensInTheScriptsLanguage() {
        let czech = Teleprompter.locale(for: "Dobrý den, dnes se podíváme na to, proč je čeština tak těžká a jak se ji naučit.")
        #expect(czech.language.languageCode?.identifier == "cs" || czech == .current)
        #expect(Teleprompter.hints(PrompterScript("I use Sharpee and Sharpee again.")) == ["Sharpee", "again"])
    }

    // MARK: Agent tools

    @Test func agentWritesAndReadsTheScript() async throws {
        let session = try savedSession(Project.empty(name: "Script"))
        defer { removeProject(session) }

        let empty = try await callToolForObject(session, "get_script")
        #expect(empty["script"] as? String == "")

        let set = try await callToolForObject(session, "set_script", ["text": text])
        #expect(set["words"] as? Int == 14)
        #expect(set["sentences"] as? Int == 4)
        #expect(set["previous_script"] as? String == "")
        #expect(session.recorder.prompter.text == text)
        let onDisk = try String(contentsOf: Teleprompter.scriptURL(session.packageURL!), encoding: .utf8)
        #expect(onDisk == text)

        let got = try await callToolForObject(session, "get_script")
        #expect(got["script"] as? String == text)
    }

    @Test func agentScriptRefusals() async throws {
        // Not saved: nowhere to keep a script.
        #expect(await refusal(sampleSession(), "get_script")?.contains("isn't saved") == true)
        let session = try savedSession(Project.empty(name: "Script"))
        defer { removeProject(session) }
        #expect(await refusal(session, "set_script", ["text": "  "]) == "Give the script's text.")
    }
}
