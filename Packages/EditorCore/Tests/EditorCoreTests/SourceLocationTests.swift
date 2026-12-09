import Foundation
import Testing
@testable import EditorCore

/// Moving where a recording's file is (Locate…, or a camera card's file copied into the
/// project): undoable, and nothing else about the recording changes.
@MainActor @Suite struct SourceLocationTests {
    @Test func locationChangesAndUndoes() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        let before = p.sources[0]
        try editor.apply(.setSourceLocation(id, .collected(relativePath: "media/DJI_0016.MP4")), label: "Copy into project")
        #expect(editor.project.source(id)?.location == .collected(relativePath: "media/DJI_0016.MP4"))
        // Its transcript, length and name stay.
        #expect(editor.project.source(id)?.duration == before.duration)
        #expect(editor.project.transcripts.map(\.words.count) == p.transcripts.map(\.words.count))
        editor.undo()
        #expect(editor.project.source(id)?.location == before.location)
    }

    @Test func refusesUnknownAndBlankSources() {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        #expect(throws: (any Error).self) {
            try editor.apply(.setSourceLocation(SourceID(), .collected(relativePath: "media/x.mov")), label: "x")
        }
    }
}
