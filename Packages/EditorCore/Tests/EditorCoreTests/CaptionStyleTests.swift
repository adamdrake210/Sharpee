import Foundation
import Testing
@testable import EditorCore

/// Caption styles saved before the font and spoken-word settings existed still open.
@Suite struct CaptionStyleTests {
    @Test func anOlderStyleWithoutTheNewSettingsStillOpens() throws {
        let old = ##"{"name":"Bold pop","mode":"wordByWord","size":74,"weight":0.62,"color":"#FFFFFF","highlightColor":"#FFD60A","outlineWidth":6,"outlineColor":"#000000","shadow":true,"boxOpacity":0.7,"uppercase":true,"maxCharacters":22,"maxWidth":0.7}"##
        let style = try JSONDecoder().decode(CaptionStyle.self, from: Data(old.utf8))
        #expect(style.name == "Bold pop" && style.mode == .wordByWord && style.size == 74 && style.maxCharacters == 22)
        #expect(style.font == nil && style.wordBoxColor == nil && !style.wordUnderline && !style.wordGrow)
    }

    @Test func theNewSettingsAreSavedAndReadBack() throws {
        var style = CaptionStyle.bold
        style.font = "Manrope"; style.weight = -0.6
        style.wordBoxColor = "#FFD60A"; style.wordUnderline = true; style.wordGrow = true
        let back = try JSONDecoder().decode(CaptionStyle.self, from: JSONEncoder().encode(style))
        #expect(back == style)
    }
}

/// A run of the same edit in quick succession (arrow-key nudges) is one undo step.
@MainActor @Suite struct JoinedUndoTests {
    @Test func quickRepeatsOfTheSameEditUndoTogether() throws {
        var project = Project(name: "t")
        let video = Video(name: "v")
        project.videos = [video]
        let editor = Editor(project: project)
        try editor.apply(.addMarker(video.id, Marker(at: .absolute(1), note: "a")), label: "Add marker")
        try editor.applyJoining([.addMarker(video.id, Marker(at: .absolute(2), note: "b"))], label: "Move")
        try editor.applyJoining([.addMarker(video.id, Marker(at: .absolute(3), note: "c"))], label: "Move")
        #expect(editor.history.map(\.label) == ["Add marker", "Move"])
        #expect(editor.project.videos[0].markers.count == 3)
        editor.undo()
        #expect(editor.project.videos[0].markers.count == 1)     // both moves undone at once
        // A different label starts a new step.
        try editor.applyJoining([.addMarker(video.id, Marker(at: .absolute(4), note: "d"))], label: "Move")
        try editor.applyJoining([.addMarker(video.id, Marker(at: .absolute(5), note: "e"))], label: "Other")
        #expect(editor.history.count == 3)
    }
}
