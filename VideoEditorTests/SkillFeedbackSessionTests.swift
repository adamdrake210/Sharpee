import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Update Skill from My Changes (AI-006): finding the AI's edit in a session and reading
/// Claude's rewritten skill.
@MainActor
struct SkillFeedbackSessionTests {
    @Test func theAIsCopyAndTheUsersFixesAreFound() async throws {
        let session = sampleSession()
        // An AI run copies the video (as Edit Whole Video with AI does) and cuts a sentence.
        let run = UUID()
        try await callTool(session, "duplicate_video", ["name": "Long-form · Talking-head monologue"], run: run)
        let copy = session.videoID
        let kept = session.resolved.keptWords
        try session.editor.applyAsRun([.deleteWords(copy, from: kept[3], through: kept[5])], label: "Cut",
                                      origin: .agent(name: "TestAgent"), run: run)
        #expect(session.skillFeedback()?.changes.isEmpty == true)

        // The user then cuts two other words by hand.
        session.perform(.deleteWords(copy, from: kept[10], through: kept[11]), label: "Cut words")
        let found = try #require(session.skillFeedback())
        #expect(found.edit.skill == "Talking-head monologue")
        #expect(found.changes.contains { $0.hasPrefix("You cut words the AI had kept") })
        #expect(!found.changes.contains { $0.hasPrefix("You put back") })
    }

    @Test func aVideoTheAIDidntMakeHasNoFeedback() {
        #expect(sampleSession().skillFeedback() == nil)
    }

    @Test func claudesNewSkillIsRead() throws {
        let answer = try JSONSerialization.data(withJSONObject: ["summary": " - Keep fillers\n", "body": "# Monologue\nKeep ums.\n"])
        let reply = try JSONSerialization.data(withJSONObject: [
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": String(decoding: answer, as: UTF8.self)]],
            "stop_reason": "end_turn", "usage": ["input_tokens": 3000, "output_tokens": 800],
        ])
        let parsed = try SkillUpdater.parse(reply)
        #expect(parsed.summary == "- Keep fillers")
        #expect(parsed.body == "# Monologue\nKeep ums.")
        #expect(parsed.cost > 0)

        let refusal = try JSONSerialization.data(withJSONObject: ["content": [], "stop_reason": "refusal"])
        #expect(throws: SkillUpdater.Failure.self) { try SkillUpdater.parse(refusal) }
        let empty = try JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": "{\"summary\": \"x\", \"body\": \"  \"}"]], "stop_reason": "end_turn",
        ])
        #expect(throws: SkillUpdater.Failure.self) { try SkillUpdater.parse(empty) }
    }
}
