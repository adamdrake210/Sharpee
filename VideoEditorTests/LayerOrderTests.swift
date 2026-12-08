import Testing
import EditorCore
@testable import VideoEditor

/// Moving layers forward and back (QUICK-010): an image added after the captions covers them
/// until it's sent back, and the preview then draws the captions on top again.
@MainActor
@Suite struct LayerOrderTests {
    /// A session with a title on one layer and, in front of it, an image showing at the same
    /// time (as when the image is added after the title).
    private func titleUnderAnImage() throws -> (EditorSession, title: Item, image: Item) {
        let session = sampleSession()
        let title = Item(start: .absolute(1), end: .absolute(4), content: .title(text: "Hello", style: "default"))
        let image = Item(start: .absolute(2), end: .absolute(6), content: .image(name: "logo"))
        session.perform(.addLayer(session.videoID, Layer(name: "Titles", kind: .title, items: [title])), label: "Add")
        session.perform(.addLayer(session.videoID, Layer(name: "Images", kind: .image, items: [image])), label: "Add")
        return (session, title, image)
    }

    @Test func sendingAnImageBackPutsTheTitleInFront() throws {
        let (session, title, image) = try titleUnderAnImage()
        #expect(session.textUnderPictures == [title.id])

        session.selection = .item(image.id)
        session.moveSelectedLayer(.backward)                  // ⌘[
        #expect(session.textUnderPictures.isEmpty)
        let names = session.video.layers.map(\.name)
        #expect(names.firstIndex(of: "Images")! < names.firstIndex(of: "Titles")!)

        session.moveSelectedLayer(.forward)                   // ⌘]
        #expect(session.textUnderPictures == [title.id])
    }

    @Test func movesThatChangeNothingAreGreyedOut() throws {
        let (session, _, image) = try titleUnderAnImage()
        let images = try #require(session.video.item(image.id)?.layer.id)
        #expect(!session.canMoveLayer(images, .forward))      // already at the front
        #expect(!session.canMoveLayer(images, .toFront))
        #expect(session.canMoveLayer(images, .backward))
        #expect(session.canMoveLayer(images, .toBack))
    }

    /// Undo puts the layer back where it was.
    @Test func undoPutsItBack() throws {
        let (session, title, image) = try titleUnderAnImage()
        let before = session.video.layers.map(\.id)
        session.selection = .item(image.id)
        session.moveSelectedLayer(.toBack)
        #expect(session.video.layers.map(\.id) != before)
        session.undo()
        #expect(session.video.layers.map(\.id) == before)
        #expect(session.textUnderPictures == [title.id])
    }
}
