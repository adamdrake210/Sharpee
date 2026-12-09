import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Save to Library (LIB-004): naming a stretch, finding a scene's stretch, and the agent's
/// save_to_library refusals. (The render itself is the exporter's, checked live: the sample
/// project has no files.)
@MainActor @Suite struct SaveToLibraryTests {
    @Test func aClipIsNamedByItsFirstWords() throws {
        let session = sampleSession()
        let words = session.resolved.keptWords
        let a = try #require(session.resolved.wordTimes[words[0]]), b = try #require(session.resolved.wordTimes[words[9]])
        let name = session.suggestedClipName(for: TimeRange(a.start, b.end))
        let expected = words.prefix(6).compactMap { session.project.word($0)?.word.text }.joined(separator: " ")
        #expect(name == expected.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
        // No words there: the project's name and where it starts.
        #expect(session.suggestedClipName(for: TimeRange(session.duration + 1, session.duration + 2)).hasPrefix(session.project.name))
    }

    @Test func fileNamesLoseSlashesAndColons() {
        #expect(EditorSession.safeFileName("  Intro: v2/final ") == "Intro- v2-final")
        #expect(EditorSession.safeFileName(String(repeating: "a", count: 200)).count == 80)
    }

    @Test func aScenesStretchCoversAllItsPieces() throws {
        let session = sampleSession()
        let first = try #require(session.resolved.segments.first)
        let range = try #require(session.sceneTime(first.segment.id))
        #expect(range.start == 0)
        let scene = session.video.scene(containing: 0)
        let last = try #require(session.resolved.segments.last { scene.contains($0.index) })
        #expect(abs(range.end - last.timeline.end) < 0.001)
    }

    /// The scene row's right-click menu: the selected stretch under the click, else the scene.
    @Test func theSceneRowSavesTheSelectionOrTheScene() throws {
        let session = sampleSession()
        // Inside the second scene (sceneStarts are spine indexes).
        let second = try #require(session.resolved.sceneStarts.dropFirst().first)
        let t = try #require(session.resolved.segments.first { $0.index == second }).timeline.start + 0.5
        let scene = try #require(session.libraryStretch(at: t))
        #expect(!scene.isSelection && scene.range.contains(t) && scene.range.duration > 1)
        session.selection = .range(TimeRange(t - 0.2, t + 1))
        let selected = try #require(session.libraryStretch(at: t))
        #expect(selected.isSelection && selected.range == TimeRange(t - 0.2, t + 1))
        #expect(session.libraryStretch(at: t + 3)?.isSelection == false)     // clicked outside it
    }

    @Test func savingNeedsAProjectOnDisk() {
        // The sample session isn't saved anywhere, so nothing can be rendered.
        #expect(sampleSession().saveToLibraryBlocker == "Open or create a project to export.")
    }

    // MARK: Agent tool

    @Test func agentSaveToLibraryRefusals() async {
        let session = sampleSession()
        #expect(await refusal(session, "save_to_library", [:]) == "Give from_word/to_word or from/to (seconds).")
        #expect(await refusal(session, "save_to_library", ["from_word": 5, "to_word": 2])?.hasPrefix("Word numbers must be") == true)
        #expect(await refusal(session, "save_to_library", ["from": 1, "to": 1.05]) == "That stretch is too short to save.")
        #expect(await refusal(session, "save_to_library", ["from": 1, "to": 5, "name": "Intro"]) == "Open or create a project to export.")
        #expect(session.savingToLibrary == nil)
    }
}
