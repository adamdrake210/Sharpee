import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Ken Burns on an image or video on a layer (FX-004): the picture moves inside the item's box,
/// which stays where it is. It used to be for scenes only.
@Suite struct LayerKenBurnsTests {
    /// 1000×500, black at the left edge to white at the right: a pixel's brightness says which
    /// part of the picture it shows (0.2 = a fifth of the way across).
    let picture: CIImage = {
        let g = CIFilter.linearGradient()
        g.point0 = CGPoint(x: 0, y: 0); g.point1 = CGPoint(x: 1000, y: 0)
        g.color0 = CIColor(red: 0, green: 0, blue: 0); g.color1 = CIColor(red: 1, green: 1, blue: 1)
        return g.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 500))
    }()
    let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    /// How far across the picture the pixel at `x` of the shown frame is (0…1).
    func across(_ image: CIImage, x: Double, y: Double = 250) -> Double {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        return Double(pixel[0])
    }

    @Test func aPanRightMovesFromTheLeftOfThePictureToTheRight() {
        let pan = KenBurns(kind: .panRight, amount: 1.25)
        let start = LayerOverlays.kenBurns(picture, pan, progress: 0)
        let end = LayerOverlays.kenBurns(picture, pan, progress: 1)
        // Shows 1/1.25 of the picture: the left 80% at the start, the right 80% at the end.
        #expect(abs(across(start, x: 0.5) - 0) < 0.01)
        #expect(abs(across(start, x: 999.5) - 0.8) < 0.01)
        #expect(abs(across(end, x: 0.5) - 0.2) < 0.01)
        #expect(abs(across(end, x: 999.5) - 1) < 0.01)
    }

    @Test func aZoomInEndsOnTheMiddle() {
        let end = LayerOverlays.kenBurns(picture, KenBurns(kind: .zoomIn, amount: 2), progress: 1)
        #expect(abs(across(end, x: 0.5) - 0.25) < 0.01 && abs(across(end, x: 999.5) - 0.75) < 0.01)
    }

    /// Regression: each frame was a crop, which Core Image rounds out to whole pixels, so the
    /// picture's size jumped a pixel from frame to frame (it shook) and could fall short of its
    /// box (a thin border). Now the size never changes and the view moves steadily.
    @Test func itMovesSmoothlyWithoutChangingSize() {
        // A pan (the middle pixel moves right across the picture) and a zoom in (a pixel near the
        // left edge moves in towards the middle): steadily, a little each frame.
        for (kind, x) in [(KenBurns.Kind.panRight, 500.0), (.zoomIn, 100.0)] {
            let move = KenBurns(kind: kind, amount: 1.37)
            var last: Double?
            for step in 0...100 {
                let frame = LayerOverlays.kenBurns(picture, move, progress: Double(step) / 100)
                #expect(frame.extent == picture.extent)
                let now = across(frame, x: x)
                if let last { #expect(now >= last && now - last < 0.01, "\(kind) step \(step): \(last) → \(now)") }
                last = now
            }
        }
        let pan = KenBurns(kind: .panRight, amount: 1.37)
        // Opaque right to the edges.
        let frame = LayerOverlays.kenBurns(picture, pan, progress: 0.43)
        var pixel = [Float](repeating: 0, count: 4)
        context.render(frame, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 500, y: 499, width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        #expect(pixel[3] > 0.99)
    }

    @Test func itIsSavedWithTheItemAndOldProjectsStillOpen() throws {
        var item = Item(start: .absolute(1), end: .absolute(4), content: .media(SourceID(), speechLocked: false))
        let old = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(old.kenBurns == nil)
        item.kenBurns = KenBurns(kind: .panLeft, amount: 1.3)
        let saved = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(saved.kenBurns == KenBurns(kind: .panLeft, amount: 1.3))
    }
}
