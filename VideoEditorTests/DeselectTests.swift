import Testing
import EditorCore
@testable import VideoEditor

/// More ways to deselect a title or caption, so its box leaves the preview: clicking it again
/// (on the preview or the timeline) and clicking an empty part of the timeline.
@MainActor
@Suite struct DeselectTests {
    private func sessionWithTwoTitles() -> (EditorSession, Item, Item) {
        let session = sampleSession()
        let a = Item(start: .absolute(1), end: .absolute(4), content: .title(text: "One", style: "default"))
        let b = Item(start: .absolute(5), end: .absolute(8), content: .title(text: "Two", style: "default"))
        session.perform(.addLayer(session.videoID, Layer(name: "Titles", kind: .title, items: [a, b])), label: "Add")
        return (session, a, b)
    }

    @Test func clickingTheSelectedItemAgainDeselectsIt() {
        let (session, a, b) = sessionWithTwoTitles()
        session.tapItem(a.id, adding: false)
        #expect(session.selectedItemIDs == [a.id])
        session.tapItem(a.id, adding: false)
        #expect(session.selectedItemIDs.isEmpty)

        // Clicking another item still swaps the selection to it.
        session.tapItem(a.id, adding: false)
        session.tapItem(b.id, adding: false)
        #expect(session.selectedItemIDs == [b.id])

        // ⇧-click still adds and removes.
        session.tapItem(a.id, adding: true)
        #expect(session.selectedItemIDs == [a.id, b.id])
        session.tapItem(a.id, adding: true)
        #expect(session.selectedItemIDs == [b.id])
    }

    @Test func clickingEmptyTimelineDeselectsItemsButKeepsWords() {
        let (session, a, b) = sessionWithTwoTitles()
        session.selection = .item(a.id)
        session.deselectItems()
        #expect(session.selection == .none)

        session.select(items: [a.id, b.id])
        session.deselectItems()
        #expect(session.selectedItemIDs.isEmpty)

        let words = session.resolved.keptWords
        session.selection = .words(from: words[0], through: words[2])
        session.deselectItems()
        #expect(session.selection == .words(from: words[0], through: words[2]))
    }
}
