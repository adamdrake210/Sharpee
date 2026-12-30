import AVFoundation
import CoreImage
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// How the compositor lays the speaker out around a headshot, side-by-side or stacked AI
/// animation (AI-015), checked on plain colours: the speaker red, the animation grey.
@Suite struct AnimationLayoutDrawTests {
    let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    let portrait = CGSize(width: 1080, height: 1920)
    let landscape = CGSize(width: 1920, height: 1080)

    func colour(_ size: CGSize, _ r: Double, _ g: Double, _ b: Double) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// The pixel's red and green at (x, y), y measured down from the top like the model.
    func pixel(_ image: CIImage, _ x: Double, _ y: Double, height: Double) -> (red: Double, green: Double) {
        var p = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &p, rowBytes: 16, bounds: CGRect(x: x, y: height - y - 1, width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        return (Double(p[0]), Double(p[1]))
    }

    /// The whole frame as the compositor draws it at `progress` into an animation of `placement`.
    /// The page is grey at 99% (as HEVC with alpha stores "solid").
    func frame(_ placement: AnimationPlacement, canvas: CGSize, at seconds: Double) -> CIImage {
        let speaker = colour(canvas, 1, 0, 0)
        let size = placement.pageSize(canvas: Canvas(width: Int(canvas.width), height: Int(canvas.height)))
        let page = CIImage(color: CIColor(red: 0.495, green: 0.495, blue: 0.495, alpha: 0.99))
            .cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let overlays = LayerOverlays(overlays: [.init(
            time: CMTimeRange(start: .zero, duration: CMTime(seconds: 10, preferredTimescale: 600)),
            trackID: kCMPersistentTrackID_Invalid, still: page, orientation: .up, transform: placement.transform,
            chromaKey: nil, blendsLikeAWebPage: true, stage: placement.movesSpeaker ? placement : nil, solid: true)])
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        var image = speaker
        if let stage = overlays.stage(at: time), stage.placement.isSplit {
            image = LayerOverlays.split(image, stage.placement, progress: stage.progress, canvas: canvas)
        }
        return overlays.draw(over: image, at: time, depth: 0, canvas: canvas, segmenter: PersonSegmenter(), speaker: speaker) { _ in nil }
    }

    @Test func stackedPutsTheSpeakerOnTopAndTheAnimationBelow() {
        let f = frame(.speakerTop, canvas: portrait, at: 5)
        #expect(pixel(f, 540, 300, height: 1920).red > 0.99)                 // the speaker, top half
        #expect(abs(pixel(f, 540, 1500, height: 1920).red - 0.5) < 0.02)      // the animation, bottom half
        let below = frame(.speakerBottom, canvas: portrait, at: 5)
        #expect(abs(pixel(below, 540, 300, height: 1920).red - 0.5) < 0.02)
        #expect(pixel(below, 540, 1500, height: 1920).red > 0.99)
    }

    @Test func sideBySidePutsTheSpeakerInOneHalf() {
        let f = frame(.speakerLeft, canvas: landscape, at: 5)
        #expect(pixel(f, 400, 540, height: 1080).red > 0.99)
        #expect(abs(pixel(f, 1500, 540, height: 1080).red - 0.5) < 0.02)
    }

    @Test func theHeadshotIsDrawnOverTheAnimationInTheCorner() {
        let f = frame(.headshot, canvas: landscape, at: 5)
        let box = AnimationPlacement.headshotBox(canvas: .landscape)
        #expect(pixel(f, box.x + box.size / 2, box.y + box.size / 2, height: 1080).red > 0.99)
        #expect(abs(pixel(f, 300, 300, height: 1080).red - 0.5) < 0.02)
    }

    /// Regression: a full-screen page's 99% alpha let the speaker show through faintly.
    @Test func aSolidPageHidesTheSpeakerCompletely() {
        let f = frame(.fullScreen, canvas: landscape, at: 5)
        let p = pixel(f, 300, 300, height: 1080)
        #expect(abs(p.red - p.green) < 0.001)
    }

    @Test func atTheStartTheSpeakerStillFillsTheFrame() {
        let f = frame(.speakerTop, canvas: portrait, at: 0)
        #expect(pixel(f, 540, 1500, height: 1920).red > 0.99)
    }
}
