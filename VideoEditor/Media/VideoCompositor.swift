import AVFoundation
import EditorCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import os

/// Draws every frame of the edited video, for the preview now and for export later, so the
/// two always match. Ported from the M0 spike (`docs/spike/SPIKE_REPORT.md`).
///
/// AVFoundation creates this object itself (we only give it the class) and calls
/// `startRequest` once per output frame. Each request comes with a `SegmentInstruction`
/// saying which track to read and which zoom to apply (and, during a crossfade, a second
/// track to fade with).
///
/// Captions and titles are drawn here for export (`SegmentInstruction.captions`). In the
/// preview they're views on top of the picture, so they can be selected and dragged, except
/// those with an image or video in front of them, which are drawn here too; both use
/// `CaptionRenderer` / `TitleRenderer`, so they look the same. Videos and images on layers
/// are drawn here in both.
final class VideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {

    // MARK: Shared GPU objects: created once per app, never per frame.

    /// One Core Image context on the GPU for the whole app. Creating one is expensive.
    /// `cacheIntermediates: false`: nothing is reused between video frames, so don't cache.
    static let ciContext = CIContext(mtlDevice: MTLCreateSystemDefaultDevice()!,
                                     options: [.cacheIntermediates: false, .name: "VideoCompositor"])

    /// The colour space of our output buffers, built from the same Rec.709 tags the buffers
    /// carry. (Spike gotcha 2: `CGColorSpace.itur_709` is *not* the same thing and made
    /// every frame ~15 levels too bright.)
    static let outputColorSpace: CGColorSpace = {
        let tags = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                    kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                    kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue()
            ?? CGColorSpace(name: CGColorSpace.itur_709)!
    }()

    // MARK: Threading

    /// AVFoundation calls us on its own threads; frames are rendered one at a time on this queue.
    private let renderQueue = DispatchQueue(label: "VideoCompositor.render", qos: .userInteractive)
    /// Set when AVFoundation cancels queued frames (e.g. after a seek), read on renderQueue.
    private let cancelFlag = OSAllocatedUnfairLock(initialState: false)
    /// Finds the person for background blur (used only on renderQueue).
    private let segmenter = PersonSegmenter()

    // MARK: What we ask AVFoundation for

    /// Source frames as 10-bit YUV, untouched. iPhone footage is HDR (HLG); we tone-map it
    /// ourselves because AVFoundation's own conversion washes out the first frames after
    /// every edit (spike gotcha 1). 8-bit sources arrive in this format too, which is fine.
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                                       kCVPixelFormatType_32BGRA],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    /// The buffers we draw into: 8-bit BGRA, readable by the GPU.
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    /// Give us HDR and wide-colour frames as they are (we convert them in `sdrImage`).
    var supportsHDRSourceFrames: Bool { true }
    var supportsWideColorSourceFrames: Bool { true }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        renderQueue.async { [self] in
            if cancelFlag.withLock({ $0 }) { request.finishCancelledRequest(); return }
            // Core Image and CoreVideo make temporary objects per frame; free them every frame.
            autoreleasepool { render(request) }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        // Mark everything already queued as cancelled, then clear the mark behind them so
        // new requests render normally.
        cancelFlag.withLock { $0 = true }
        renderQueue.async { [self] in cancelFlag.withLock { $0 = false } }
    }

    // MARK: Rendering

    private func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "VideoCompositor", code: 1))
            return
        }
        let canvas = request.renderContext.size
        let canvasRect = CGRect(origin: .zero, size: canvas)
        let black = CIImage(color: .black).cropped(to: canvasRect)
        let instruction = request.videoCompositionInstruction as? SegmentInstruction
        let time = request.compositionTime

        // One recording's frame, framed and zoomed for the canvas. A missing source frame is
        // normal (e.g. the first frame of an iPhone file starts at 0.04 s). Always output
        // *something*: failing a request stalls AVPlayer for good (spike gotcha 4), so a
        // missing frame is drawn as black.
        func picture(_ p: SegmentInstruction.Picture?) -> CIImage {
            guard let p else { return black }
            let source: CIImage
            if let still = p.still {
                source = still
            } else if p.trackID != kCMPersistentTrackID_Invalid, let frame = request.sourceFrame(byTrackID: p.trackID) {
                var image = Self.sdrImage(frame)
                // Background blur works on the frame as stored, before it's turned upright,
                // so Vision's mask lines up with it.
                if let radius = p.blur, radius > 0 {
                    // The prepared outline if it's been made, otherwise found live.
                    if let mask = p.masks?.mask(at: p.sourceTime(time)) {
                        image = PersonSegmenter.blend(image, mask: PersonSegmenter.fit(mask, to: image.extent), radius: radius)
                    } else {
                        image = segmenter.blurBackground(image, frame: frame, track: p.trackID, radius: radius)
                    }
                }
                source = image.oriented(p.orientation)
            } else {
                return black
            }
            let (zoom, focus) = p.framing(at: time)
            let fit = p.fitsOddShape && Self.oddShape(source.extent.size, canvas: canvas)
            var framed = Self.fill(source, canvas: canvas, zoom: zoom,
                                   center: CGPoint(x: p.zoom?.centerX ?? 0.5, y: p.zoom?.centerY ?? 0.5), focus: focus,
                                   cropX: p.cropX(at: time), fit: fit)
            // Colour after framing: per pixel, so cheaper at the frame's size than the source's.
            if let color = p.color { framed = Self.adjust(framed, color) }
            // Shown whole (a phone's screen): its background shows around it (REC-012).
            let behind = fit ? SceneBackdrop.image(p.background ?? .black, picture: source, canvas: canvas) : black
            return framed.composited(over: behind)
        }

        var image = picture(instruction?.main)

        // Transition (OVL-003): mix the outgoing and incoming scenes.
        if let blend = instruction?.blend {
            let second = picture(blend.picture)
            let (from, to) = blend.incomingIsSecond ? (image, second) : (second, image)
            let p = blend.progress(at: time)
            switch blend.kind {
            case .crossfade:
                image = Self.dissolve(from, to, p, canvas: canvasRect)
            case .crossZoom:
                image = Self.crossZoom(from, to, p, canvas: canvasRect)
            }
        }

        // Videos, images, titles and captions on layers, layer by layer from the back, so a
        // picture on a layer in front of the captions covers them (QUICK-010).
        let layers = instruction?.layers, captions = instruction?.captions
        // A side-by-side or stacked animation moves the speaker into one half; a headshot animation draws
        // the speaker over itself, in a corner (AI-015).
        let speaker = image
        if let stage = layers?.stage(at: time), stage.placement.isSplit {
            image = LayerOverlays.split(image, stage.placement, progress: stage.progress, canvas: canvas)
        }
        for depth in (layers?.depths ?? []).union(captions?.depths ?? []).sorted() {
            if let layers {
                image = layers.draw(over: image, at: time, depth: depth, canvas: canvas, segmenter: segmenter,
                                    speaker: speaker) { request.sourceFrame(byTrackID: $0) }
            }
            if let captions, let text = captions.image(at: time.seconds, depth: depth, canvas: canvas) {
                image = text.composited(over: image)
            }
        }

        // Draw straight into AVFoundation's output buffer on the GPU.
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = Self.outputColorSpace
        do {
            _ = try Self.ciContext.startTask(toRender: image, to: destination).waitUntilCompleted()
        } catch {
            request.finish(with: error)
            return
        }
        // We drew Rec.709 (SDR) pixels; label the buffer so it isn't shown as HDR.
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        request.finish(withComposedVideoFrame: output)
    }

    /// Colour adjustment (FX-002). White balance and exposure work on linear light (Core
    /// Image's working space), as a camera would; contrast and saturation on gamma-encoded
    /// values, so contrast pivots around mid grey instead of darkening the picture (in linear
    /// light, 0.5 is a bright grey).
    static func adjust(_ image: CIImage, _ c: ColorAdjust) -> CIImage {
        var out = image
        if c.temperature != 0 || c.tint != 0 {
            let g = c.channelGains
            out = out.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g.red, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g.green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g.blue, w: 0)])
        }
        if c.exposure != 0 {
            out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: c.exposure])
        }
        if c.contrast != 0 || c.saturation != 0 {
            out = out.applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputContrastKey: 1 + c.contrast * 0.5,
                    kCIInputSaturationKey: 1 + c.saturation,
                    kCIInputBrightnessKey: 0])
                .applyingFilter("CISRGBToneCurveToLinear")
        }
        return out
    }

    /// `from` dissolving into `to`; `p` 0…1.
    static func dissolve(_ from: CIImage, _ to: CIImage, _ p: Double, canvas: CGRect) -> CIImage {
        let f = CIFilter.dissolveTransition()
        f.inputImage = from
        f.targetImage = to
        f.time = Float(p)
        return f.outputImage?.cropped(to: canvas) ?? to
    }

    /// Cross zoom: the outgoing scene rushes towards the viewer (zooming in, speeding up),
    /// swaps with the incoming scene at the midpoint, which arrives zoomed in and settles back
    /// to normal (slowing down). A zoom blur, strongest in the middle, sells the motion.
    static func crossZoom(_ from: CIImage, _ to: CIImage, _ p: Double, canvas: CGRect) -> CIImage {
        let centre = CGPoint(x: canvas.midX, y: canvas.midY)
        func zoomed(_ image: CIImage, _ scale: Double) -> CIImage {
            image.transformed(by: CGAffineTransform(translationX: -centre.x, y: -centre.y)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y)))
                .cropped(to: canvas)
        }
        let maxZoom = 2.0
        let outgoing = zoomed(from, 1 + (maxZoom - 1) * p * p)                 // eases in
        let incoming = zoomed(to, 1 + (maxZoom - 1) * (1 - p) * (1 - p))       // eases out
        // A quick swap around the middle (from 40% to 60% of the way).
        let swap = min(1, max(0, (p - 0.4) / 0.2))
        let mixed = dissolve(outgoing, incoming, swap * swap * (3 - 2 * swap), canvas: canvas)
        let blur = CIFilter.zoomBlur()
        // Repeat the edge pixels outwards, so the blur doesn't pull black in from outside.
        blur.inputImage = mixed.clampedToExtent()
        blur.center = centre
        blur.amount = Float(sin(Double.pi * p) * 30 * canvas.height / 1080)
        return blur.outputImage?.cropped(to: canvas) ?? mixed
    }

    /// Scales the source to fill the canvas (cropping the edges if the shape differs), times
    /// the zoom, in **one** high-quality resample. Doing fill and zoom as one step means a 4K
    /// source is resampled once, straight from its own pixels, which keeps zooms sharp.
    ///
    /// `center` is the point of the picture the zoom closes in on, normalised with (0,0) at
    /// the top-left (like everything in the model).
    ///
    /// `focus` (Ken Burns) instead says which part of the zoomed picture shows: 0 = its
    /// left/top edge, 1 = its right/bottom edge. That uses all the picture beyond the frame,
    /// so a tall photo can pan from top to bottom even at 100%.
    ///
    /// `cropX` (a vertical Short's crop, SHORT-004) keeps that point of the picture (0…1 across)
    /// in the middle of the frame, as far as the picture's edges allow.
    /// Whether a picture is a very different shape from a landscape frame (more than 20%
    /// narrower or wider): a recorded window, not a whole display (a MacBook display, ~15% taller than 16:9, still fills).
    static func oddShape(_ size: CGSize, canvas: CGSize) -> Bool {
        guard canvas.width >= canvas.height, size.width > 0, size.height > 0 else { return false }
        let ratio = (size.width / size.height) / (canvas.width / canvas.height)
        return ratio > 1.2 || ratio < 1 / 1.2
    }

    /// `fit`: the whole picture inside the frame (black around it) instead of filling it.
    static func fill(_ source: CIImage, canvas: CGSize, zoom: Double, center: CGPoint, focus: CGPoint? = nil,
                     cropX: Double? = nil, fit: Bool = false) -> CIImage {
        let extent = source.extent
        let fillScale = fit ? min(canvas.width / extent.width, canvas.height / extent.height)
            : max(canvas.width / extent.width, canvas.height / extent.height)
        let scale = fillScale * zoom
        var image = source.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        if abs(scale - 1) > 0.0001 {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = image
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1
            image = lanczos.outputImage ?? image
        }
        // Where the picture sits at 100%: centred on the canvas.
        let w1 = extent.width * fillScale, h1 = extent.height * fillScale
        let x1 = (canvas.width - w1) / 2, y1 = (canvas.height - h1) / 2
        // Zooming keeps the `center` point where it was. (Core Image's y axis points up,
        // so the model's top-left y is flipped.)
        let cx = center.x, cy = 1 - center.y
        var x = x1 + cx * w1 * (1 - zoom)
        var y = y1 + cy * h1 * (1 - zoom)
        // Never let the zoom pull the picture's edge into the frame.
        let w = w1 * zoom, h = h1 * zoom
        if w >= canvas.width { x = min(0, max(canvas.width - w, x)) }
        if h >= canvas.height { y = min(0, max(canvas.height - h, y)) }
        if let cropX, w > canvas.width {
            x = min(0, max(canvas.width - w, canvas.width / 2 - cropX * w))
        }
        if let focus {
            x = (canvas.width - w) * focus.x
            y = (canvas.height - h) * (1 - focus.y)          // y points up in Core Image
        }
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: x - e.minX, y: y - e.minY))
            .cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// The source frame as standard-range (SDR) colour. HDR frames (HLG or PQ, e.g. iPhone
    /// footage) are tone-mapped with `CIToneMapHeadroom`: a pure function of the pixels, so
    /// preview and export come out identical. SDR frames pass straight through.
    static func sdrImage(_ buffer: CVPixelBuffer) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
        let isHDR = transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        guard isHDR else { return image }
        let toneMap = CIFilter.toneMapHeadroom()
        toneMap.inputImage = image
        // HLG's nominal peak is 1000 nits over a 203-nit reference white: headroom ≈ 4.93.
        toneMap.sourceHeadroom = Float(image.contentHeadroom > 1 ? image.contentHeadroom : 4.93)
        toneMap.targetHeadroom = 1
        return toneMap.outputImage ?? image
    }
}
