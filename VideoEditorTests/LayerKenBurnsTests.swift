import CoreImage
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Ken Burns on an image or video on a layer (FX-004): the picture moves inside the item's box,
/// which stays where it is. It used to be for scenes only.
@Suite struct LayerKenBurnsTests {
    let picture = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 500))

    @Test func aPanRightMovesFromTheLeftOfThePictureToTheRight() {
        let pan = KenBurns(kind: .panRight, amount: 1.25)
        let start = LayerOverlays.kenBurns(picture, pan, progress: 0).extent
        let end = LayerOverlays.kenBurns(picture, pan, progress: 1).extent
        // The same shape as the picture, 1/1.25 of its size.
        #expect(start.width == 800 && start.height == 400)
        #expect(start.minX == 0 && end.maxX == 1000)
        #expect(start.midY == 250 && end.midY == 250)
    }

    @Test func aZoomInEndsOnTheMiddle() {
        let zoom = KenBurns(kind: .zoomIn, amount: 1.5)
        #expect(LayerOverlays.kenBurns(picture, zoom, progress: 0).extent == picture.extent)
        let end = LayerOverlays.kenBurns(picture, zoom, progress: 1).extent
        // Core Image rounds the window out to whole pixels on each side.
        #expect(abs(end.width - 1000 / 1.5) <= 2 && abs(end.midX - 500) <= 1 && abs(end.midY - 250) <= 1, "\(end)")
    }

    @Test func panUpStartsAtTheBottomOfThePicture() {
        // Core Image's y runs up, so the bottom of the picture is low y.
        let start = LayerOverlays.kenBurns(picture, KenBurns(kind: .panUp, amount: 1.25), progress: 0).extent
        #expect(start.minY == 0)
    }

    @Test func itIsSavedWithTheItemAndOldProjectsStillOpen() throws {
        var item = Item(start: .absolute(1), end: .absolute(4),
                        content: .media(SourceID(), speechLocked: false))
        let old = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(old.kenBurns == nil)
        item.kenBurns = KenBurns(kind: .panLeft, amount: 1.3)
        let saved = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(saved.kenBurns == KenBurns(kind: .panLeft, amount: 1.3))
    }
}
