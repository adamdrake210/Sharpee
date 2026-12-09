import Foundation
import Testing
@testable import EditorCore

/// Renaming a recording (a take renamed in the library sidebar): undoable, trimmed, never empty.
@MainActor @Suite struct RenameSourceTests {
    @Test func renamesAndUndoes() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        let before = p.sources[0]
        try editor.apply(.renameSource(id, "  Intro camera "), label: "Rename take")
        #expect(editor.project.source(id)?.name == "Intro camera")
        // Only the name changes.
        #expect(editor.project.source(id)?.location == before.location)
        editor.undo()
        #expect(editor.project.source(id)?.name == before.name)
    }

    @Test func refusesEmptyNamesAndUnknownSources() {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        #expect(throws: (any Error).self) { try editor.apply(.renameSource(p.sources[0].id, "   "), label: "x") }
        #expect(throws: (any Error).self) { try editor.apply(.renameSource(SourceID(), "Intro"), label: "x") }
        #expect(editor.project.sources[0].name == p.sources[0].name)
    }
}
