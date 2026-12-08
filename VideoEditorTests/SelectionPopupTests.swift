import AppKit
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The transcript's selection popup (QUICK-009) and its Zoom (QUICK-003).
@MainActor @Suite struct SelectionPopupTests {
    func selectWords(_ session: EditorSession, _ a: Int, _ b: Int) {
        let words = session.resolved.keptWords
        session.selection = .words(from: words[a], through: words[b])
    }

    /// The zoom at a moment (the sample project already has a zoomed stretch).
    func zoom(_ session: EditorSession, at t: Double) -> Zoom? { session.resolved.segment(at: t)?.segment.zoom }

    /// Four words in a row with no zoom on them yet.
    func unzoomedWords(_ session: EditorSession) throws -> Int {
        let words = session.resolved.keptWords
        return try #require((0..<(words.count - 4)).first { i in
            (i...i + 3).allSatisfy { k in session.resolved.wordTimes[words[k]].map { zoom(session, at: $0.start + 0.01) == nil } ?? false }
        })
    }

    @Test func zoomOnTheSelectedWordsOnlyAndBackOff() throws {
        let session = sampleSession()
        let scenes = session.resolved.sceneStarts.count
        let i = try unzoomedWords(session)
        selectWords(session, i, i + 3)
        let range = try #require(session.selectedWordsTime)
        // The zoom everywhere else, to check nothing else changes.
        let elsewhere = stride(from: 0.0, to: session.duration, by: 0.25).filter { $0 < range.start - 0.1 || $0 > range.end + 0.1 }
        let before = elsewhere.map { zoom(session, at: $0) }

        #expect(!session.selectionIsZoomed)
        session.toggleZoomOnSelection()
        #expect(session.selectionIsZoomed)
        #expect(zoom(session, at: (range.start + range.end) / 2) == EditorSession.defaultZoom)
        #expect(elsewhere.map { zoom(session, at: $0) } == before)
        #expect(session.resolved.sceneStarts.count == scenes)          // no scenes were split

        session.toggleZoomOnSelection()
        #expect(!session.selectionIsZoomed)
        #expect(zoom(session, at: (range.start + range.end) / 2) == nil)
        #expect(elsewhere.map { zoom(session, at: $0) } == before)
    }

    /// Z zooms the selected words when there are some, else the scene under the playhead.
    @Test func zKeyZoomsTheSelectionOrTheScene() throws {
        let session = sampleSession()
        let i = try unzoomedWords(session)
        selectWords(session, i, i + 3)
        let range = try #require(session.selectedWordsTime)
        #expect(session.handleShortcutKey("z"))
        #expect(session.selectionIsZoomed)
        #expect(zoom(session, at: range.start - 0.3) == nil)             // not the whole scene

        let other = sampleSession()
        other.seek(to: range.start)
        #expect(other.handleShortcutKey("z"))
        #expect(other.sceneAtPlayhead?.segment.zoom != nil)
    }

    /// Shown for a word selection, placed over the words, gone once the selection changes.
    @Test func showsOverTheSelectionAndHidesWhenItChanges() async throws {
        let session = sampleSession()
        let view = TranscriptTextView(session: session)
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 2000)
        view.relayoutIfNeeded()
        selectWords(session, 10, 14)
        view.syncWithSession()
        view.showSelectionPopup()
        let popup = try #require(view.selectionPopup)
        #expect(!popup.isHidden)
        // Near the first selected word: just above its line, or just below the last.
        let first = try #require(view.layout.boxOfWord[session.resolved.keptWords[10]].map { view.layout.boxes[$0] })
        #expect(abs(popup.frame.maxY - first.rowTop) < 10 || popup.frame.minY > first.frame.minY)

        session.selection = .none
        view.syncWithSession()
        #expect(popup.isHidden)

        // Nothing selected: nothing shown.
        view.showSelectionPopup()
        #expect(popup.isHidden)
    }

    @Test func mostUsedCombosComeFirst() {
        let session = sampleSession()
        let list = session.popupCombos(limit: 100)
        #expect(zip(list, list.dropFirst()).allSatisfy { $0.useCount >= $1.useCount })
    }

    /// The agent's zoom tool: words or seconds, and amount 1 takes it off.
    @Test func agentZoomsAStretch() async throws {
        let session = sampleSession()
        let i = try unzoomedWords(session)
        let words = session.resolved.keptWords
        let start = try #require(session.resolved.wordTimes[words[i]]?.start)
        let r = try await callToolForObject(session, "zoom", ["from_word": i, "to_word": i + 3, "amount": 1.2])
        #expect(num(r["zoom"]) == 1.2)
        #expect(zoom(session, at: start + 0.05)?.amount == 1.2)
        #expect(zoom(session, at: start - 0.3) == nil)
        _ = try await callTool(session, "zoom", ["from_word": i, "to_word": i + 3, "amount": 1.0])
        #expect(zoom(session, at: start + 0.05) == nil)
        #expect(await refusal(session, "zoom", [:]) == "Give from_word/to_word or from/to (seconds).")
        #expect(await refusal(session, "zoom", ["from_word": 5, "to_word": 2])?.contains("Word numbers") == true)
    }
}
