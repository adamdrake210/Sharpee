import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Calls an agent tool as TestAgent would (through `AgentTools.run`, like the MCP and REST
/// servers) and returns its result.
@MainActor @discardableResult
func callTool(_ session: EditorSession, _ name: String, _ args: [String: Any] = [:],
              agent: String = "TestAgent", run: UUID? = nil) async throws -> Any {
    try await AgentTools.run(name, args, session: session, agent: agent, run: run)
}

/// A tool's result as a JSON object.
@MainActor
func callToolForObject(_ session: EditorSession, _ name: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
    try #require(try await callTool(session, name, args) as? [String: Any])
}

/// The message a tool refuses with, or nil if it didn't refuse.
@MainActor
func refusal(_ session: EditorSession, _ name: String, _ args: [String: Any] = [:]) async -> String? {
    do { _ = try await callTool(session, name, args); return nil }
    catch let failure as AgentTools.Failure { return failure.message }
    catch { return "\(error)" }
}

/// A number from a tool's result (they come as NSDecimalNumber, Double or Int).
func num(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

/// The sample project (no files on disk), with nothing selected and the playhead at 0.
@MainActor
func sampleSession() -> EditorSession {
    let session = EditorSession.sample()
    session.selection = .none
    session.seek(to: 0)
    return session
}

/// Waits (up to `seconds`) until `condition` is true; the session saves and rebuilds on the
/// main loop's next turn after an edit.
@MainActor
func waitUntil(_ seconds: Double = 2, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// A project saved in the tests' own projects folder, opened in a session (deleted with
/// `removeProject`).
@MainActor
func savedSession(_ project: Project) throws -> EditorSession {
    let url = AppState.projectsFolder.appending(path: "\(project.name)-\(UUID()).\(ProjectStore.fileExtension)")
    try ProjectStore.save(project, to: url)
    return EditorSession(project: project, package: url)
}

@MainActor
func removeProject(_ session: EditorSession) {
    session.close()
    if let url = session.packageURL { try? FileManager.default.removeItem(at: url) }
}
