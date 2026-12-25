import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// While an agent's tool call waits (get_export can wait up to 50 s), the session used to stay
/// in "agent mode": the user's own edits were labelled as the agent's, and errors meant for them
/// went to the agent instead of showing.
@MainActor
@Suite struct AgentWaitTests {
    func addMarker(_ session: EditorSession, note: String) {
        session.perform(.addMarker(session.videoID, Marker(at: .absolute(1), note: note)), label: "Add marker")
    }

    @Test func whatTheUserDoesWhileAnAgentWaitsForAnExportIsTheirs() async throws {
        let session = EditorSession.sample()
        session.exportJob.progress = 0.5                    // as if an export were running
        let call = Task { _ = try await AgentTools.run("get_export", ["wait": 10], session: session, agent: "TestAgent") }
        try await Task.sleep(for: .milliseconds(400))   // the agent is waiting now

        addMarker(session, note: "the user's")
        session.lastError = "Voice Clean-up failed"       // a job of the user's fails meanwhile
        session.exportJob.progress = nil                    // the export ends; the call returns
        try await call.value

        #expect(session.editor.history.last?.label == "Add marker")
        #expect(session.editor.history.last?.origin == .user)
        #expect(session.lastError == "Voice Clean-up failed")   // still shown to the user
        #expect(session.agentOrigin == nil)
    }

    @Test func anAgentsOwnEditsAreStillItsOwn() async throws {
        let session = EditorSession.sample()
        _ = try await AgentTools.run("add_marker", ["time": 1.0, "note": "TestAgent's"], session: session, agent: "TestAgent")
        #expect(session.editor.history.last?.origin == .agent(name: "TestAgent"))
        #expect(session.agentOrigin == nil)
    }

    @Test func anErrorTheAgentCausedBeforeWaitingGoesToTheAgent() async throws {
        let session = EditorSession.sample()
        session.agentOrigin = .agent(name: "TestAgent")
        session.lastErrorBeforeAgent = nil
        session.lastError = "TestAgent's mistake"          // caused by the call, before its wait
        await session.pausingAgent { }
        #expect(session.agentError == "TestAgent's mistake")
        #expect(session.lastError == nil)
        #expect(session.agentOrigin == .agent(name: "TestAgent"))   // back after the wait
    }
}
