import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import Vision

/// Background blur (FX-001): keeps the person sharp and blurs everything behind them.
///
/// Apple's Vision framework finds the person in each frame (`VNGeneratePersonSegmentationRequest`)
/// and gives back a small black-and-white "mask": white where the person is. The frame is
/// blurred, and the mask chooses, pixel by pixel, between the sharp frame and the blurred one.
///
/// Uses the `.balanced` quality, which runs in ~11 ms a frame, fast enough to play at 30 fps
/// (the M0 spike measured `.accurate` at ~38 ms, too slow live). One per compositor, used only
/// on its render queue, so it needs no locking.
nonisolated final class PersonSegmenter {
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8   // 1 byte per pixel: 0 background … 255 person
        return r
    }()
    /// One per video track: a sequence handler keeps what it learned from the previous frame
    /// (it smooths the mask over time), so two recordings in a crossfade don't share one.
    private var handlers: [CMPersistentTrackID: VNSequenceRequestHandler] = [:]

    /// `image`: the frame (as `frame`'s pixels, not turned upright yet). `radius`: the
    /// blur's strength in pixels of a 1080p picture. Returns the frame unchanged if Vision fails.
    func blurBackground(_ image: CIImage, frame: CVPixelBuffer, track: CMPersistentTrackID, radius: Double) -> CIImage {
        let handler = handlers[track] ?? VNSequenceRequestHandler()
        handlers[track] = handler
        guard (try? handler.perform([request], on: frame)) != nil,
              let maskBuffer = request.results?.first?.pixelBuffer else { return image }
        let extent = image.extent
        // Vision's mask has its own size and shape (e.g. 512×384, 4:3 for a 16:9 frame) but
        // covers the whole frame, so it's stretched to the frame in each direction separately
        // (spike gotcha: scaling it evenly put the sharp area above the head).
        return Self.blend(image, mask: Self.fit(CIImage(cvPixelBuffer: maskBuffer), to: extent), radius: radius)
    }

    /// Stretches a mask over the frame. Masks cover the whole frame whatever their own shape.
    static func fit(_ mask: CIImage, to extent: CGRect) -> CIImage {
        mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                               y: extent.height / mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    /// Mixes the sharp frame (where the mask is white) with a blurred copy (where it's black).
    static func blend(_ image: CIImage, mask: CIImage, radius: Double) -> CIImage {
        let extent = image.extent
        // The strength is set for a 1080p picture; a 4K frame needs twice the blur to look the same.
        let sigma = radius * min(extent.width, extent.height) / 1080
        // clampedToExtent repeats the edge pixels outwards, so the blur doesn't pull in black
        // at the edges of the frame.
        // Only the background is blurred: blurring the whole frame would smear the person's
        // colours into the background around them (a light halo at the shoulders). So the
        // person is cut out first (made see-through), the rest blurred, and then each pixel
        // divided by how much background went into it ("unpremultiplying"), which fills the
        // edge with nearby background instead of the person.
        let background = image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: extent),
            kCIInputMaskImageKey: mask.applyingFilter("CIColorInvert")])
        let blurred = background.clampedToExtent().applyingGaussianBlur(sigma: sigma)
            .unpremultiplyingAlpha().settingAlphaOne(in: extent).cropped(to: extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image          // where the mask is white: the person, sharp
        blend.backgroundImage = blurred   // where it's black: the background, blurred
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: extent) ?? image
    }
}
