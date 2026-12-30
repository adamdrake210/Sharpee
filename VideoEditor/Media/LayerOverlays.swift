import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import EditorCore
import os

/// Videos and images on layers (OVL-001, OVL-006), drawn over the scenes by the compositor,
/// in the preview and the export alike.
///
/// The composition builder gives every layer video its own stretch of a composition track
/// (videos that overlap in time go on different tracks) and records here where each one is
/// and how to draw it. The compositor then asks for what shows at a moment. Like
/// `CaptionOverlays`, it's prepared once per build and only read afterwards, so the
/// compositor's threads can use it freely.
nonisolated final class LayerOverlays: @unchecked Sendable {
    struct Overlay {
        /// When it shows, in composition time.
        let time: CMTimeRange
        /// Where its frames come from: a composition track (video) or a still image.
        let trackID: CMPersistentTrackID
        let still: CIImage?
        let orientation: CGImagePropertyOrientation
        /// Position (top-left) and width as a fraction of the frame's width.
        let transform: Transform
        let chromaKey: ChromaKey?
        /// Background blur (FX-001): its strength, or nil for none.
        var blur: Double? = nil
        /// The recording's prepared outlines (nil until made: the person is then found live),
        /// and recording time = composition time + `sourceOffset`.
        var masks: MaskStore? = nil
        var sourceOffset: Double = 0
        /// Its layer's place in the stack (index in `Video.layers`, back to front), so text on
        /// other layers can be drawn between them (QUICK-010).
        var depth: Int = 0
        /// Cut to a box with rounded corners, e.g. a round camera bubble (REC-006 layouts).
        var shape: PictureShape? = nil
        /// A slow zoom or pan inside its box over `time` (FX-004).
        var kenBurns: KenBurns? = nil
        /// An AI animation (ANIM-001): blended the way a web browser blends, on gamma-encoded
        /// colours, so a see-through panel looks as dark as it was designed (Core Image's own
        /// blending is in linear light, which makes see-through dark shapes look lighter).
        var blendsLikeAWebPage = false
        /// An animation that moves the speaker (headshot or side by side): the scene's picture
        /// is laid out around it while it plays, gliding there and back.
        var stage: AnimationPlacement? = nil
        /// A page that paints every pixel (any placement but Over): shown fully solid. HEVC
        /// with alpha keeps "solid" at about 99% (alpha 253 of 255), which let a bright picture
        /// behind show through faintly.
        var solid = false
    }

    /// Back to front.
    let overlays: [Overlay]
    /// Every layer with an overlay on it.
    let depths: Set<Int>

    init(overlays: [Overlay]) { self.overlays = overlays; depths = Set(overlays.map(\.depth)) }

    var isEmpty: Bool { overlays.isEmpty }

    /// Tracks the compositor must be handed frames from during `range`.
    func trackIDs(overlapping range: CMTimeRange) -> [CMPersistentTrackID] {
        Array(Set(overlays.filter { $0.trackID != kCMPersistentTrackID_Invalid && $0.time.intersection(range).duration > .zero }
            .map(\.trackID)))
    }

    /// A headshot or side-by-side animation playing at `time`: its placement and how far the
    /// layout is in place (0 = the plain video, 1 = in place; see `AnimationPlacement.progress`).
    func stage(at time: CMTime) -> (placement: AnimationPlacement, progress: Double)? {
        guard let o = overlays.first(where: { $0.stage != nil && $0.time.containsTime(time) }), let placement = o.stage else { return nil }
        return (placement, Self.progress(of: o, at: time))
    }

    private static func progress(of o: Overlay, at time: CMTime) -> Double {
        AnimationPlacement.progress(at: (time - o.time.start).seconds, duration: o.time.duration.seconds)
    }

    /// Draws the overlays on layer `depth` showing at `time` over `image`.
    /// `segmenter`: finds the person live for a blur whose outlines aren't made yet.
    /// `speaker`: the scene's own picture, drawn as the headshot over a headshot animation.
    func draw(over image: CIImage, at time: CMTime, depth: Int, canvas: CGSize, segmenter: PersonSegmenter,
              speaker: CIImage? = nil, frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        var result = image
        for o in overlays where o.depth == depth && o.time.containsTime(time) {
            var picture: CIImage
            if let still = o.still {
                picture = still
            } else if let buffer = frame(o.trackID) {
                picture = VideoCompositor.sdrImage(buffer)
                // Background blur works on the frame as stored, before it's turned upright, so
                // the mask lines up with it (as for scenes, see VideoCompositor).
                if let radius = o.blur, radius > 0 {
                    if let mask = o.masks?.mask(at: time.seconds + o.sourceOffset) {
                        picture = PersonSegmenter.blend(picture, mask: PersonSegmenter.fit(mask, to: picture.extent), radius: radius)
                    } else {
                        picture = segmenter.blurBackground(picture, frame: buffer, track: o.trackID, radius: radius)
                    }
                }
                picture = picture.oriented(o.orientation)
            } else {
                continue
            }
            if let kenBurns = o.kenBurns {
                let d = o.time.duration.seconds
                picture = Self.kenBurns(picture, kenBurns, progress: d > 0 ? (time - o.time.start).seconds / d : 0)
            }
            // Over black of its own size, so it's fully solid. (Not `settingAlphaOne(in:)`: on the
            // decoded HEVC frames of a half-height page it blacked out the rest of the frame.)
            if o.solid { picture = picture.composited(over: CIImage(color: .black).cropped(to: picture.extent)) }
            if let key = o.chromaKey { picture = ChromaKeyFilter.apply(key, to: picture) }
            if let shape = o.shape { picture = Self.shaped(picture, shape) }
            // Scale to its width on the frame, and place its top-left corner (the model's y
            // runs down; Core Image's runs up).
            let e = picture.extent
            guard e.width > 0, e.height > 0 else { continue }
            let s = o.transform.scale * canvas.width / e.width
            let w = e.width * s, h = e.height * s
            var x = o.transform.x * canvas.width
            var y = canvas.height - o.transform.y * canvas.height - h
            // Side by side or stacked: the panel slides in beside the speaker (and out again at
            // the end).
            if let stage = o.stage, stage.isSplit {
                let start = stage.split(progress: Self.progress(of: o, at: time)).animationStart
                if stage.isStacked { y = canvas.height - start * canvas.height - h } else { x = start * canvas.width }
            }
            picture = picture.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
                .concatenating(CGAffineTransform(scaleX: s, y: s))
                .concatenating(CGAffineTransform(translationX: x, y: y)))
            if o.blendsLikeAWebPage {
                let page = picture.applyingFilter("CILinearToSRGBToneCurve")
                let below = result.applyingFilter("CILinearToSRGBToneCurve")
                result = page.composited(over: below).applyingFilter("CISRGBToneCurveToLinear")
            } else {
                result = picture.composited(over: result)
            }
            if o.stage == .headshot, let speaker {
                result = Self.headshot(speaker, progress: Self.progress(of: o, at: time), canvas: canvas).composited(over: result)
            }
        }
        return result.cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// The scene's picture beside a side-by-side or stacked animation: in a box that shrinks
    /// from the whole frame to one half as `progress` goes from 0 to 1. The speaker keeps their
    /// size; side by side the box shows the middle of the picture, stacked the part a little
    /// above the middle (where a speaker's face usually is in a vertical video).
    static func split(_ speaker: CIImage, _ placement: AnimationPlacement, progress: Double, canvas: CGSize) -> CIImage {
        let s = placement.split(progress: progress)
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: canvas))
        // How far to move the picture along the split (a fraction of the frame), keeping the
        // point of interest in the middle of the box but never uncovering the box.
        let focus = placement.isStacked ? 0.42 : 0.5
        let shift = min(s.speakerStart, max(s.speakerStart + s.speakerLength - 1, s.speakerStart + s.speakerLength / 2 - focus))
        if placement.isStacked {
            // The model measures down from the top; Core Image's y runs up.
            let box = CGRect(x: 0, y: canvas.height * (1 - s.speakerStart - s.speakerLength),
                             width: canvas.width, height: s.speakerLength * canvas.height)
            return speaker.transformed(by: CGAffineTransform(translationX: 0, y: -shift * canvas.height)).cropped(to: box).composited(over: black)
        }
        let box = CGRect(x: s.speakerStart * canvas.width, y: 0, width: s.speakerLength * canvas.width, height: canvas.height)
        return speaker.transformed(by: CGAffineTransform(translationX: shift * canvas.width, y: 0)).cropped(to: box).composited(over: black)
    }

    /// The scene's picture as the headshot over a full-screen animation: from the whole frame
    /// (`progress` 0) to a circle in the bottom-right corner showing the speaker's face (1).
    static func headshot(_ speaker: CIImage, progress p: Double, canvas: CGSize) -> CIImage {
        let c = Canvas(width: Int(canvas.width.rounded()), height: Int(canvas.height.rounded()))
        let box = AnimationPlacement.headshotBox(canvas: c), source = AnimationPlacement.headshotSource(canvas: c)
        // The model measures from the top; Core Image's y runs up.
        func rect(_ x: Double, _ y: Double, _ size: Double) -> CGRect {
            CGRect(x: x, y: canvas.height - y - size, width: size, height: size)
        }
        func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
            CGRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
                   width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
        }
        let full = CGRect(origin: .zero, size: canvas)
        let to = mix(full, rect(box.x, box.y, box.size))
        var from = mix(full, rect(source.x, source.y, source.size))
        // The part shown has the box's shape (both go from the frame's shape to a square).
        let aspect = to.width / max(1, to.height)
        if from.width / from.height > aspect {
            let w = from.height * aspect
            from = CGRect(x: from.midX - w / 2, y: from.minY, width: w, height: from.height)
        } else {
            let h = from.width / aspect
            from = CGRect(x: from.minX, y: from.midY - h / 2, width: from.width, height: h)
        }
        let scale = to.height / max(1, from.height)
        let picture = speaker.cropped(to: from)
            .transformed(by: CGAffineTransform(translationX: -from.minX, y: -from.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: to.minX, y: to.minY)))
        guard p > 0.001 else { return picture }
        return shaped(picture, PictureShape(corners: 0.5 * p, ring: .init(colour: "#FFFFFF", width: 0.02 * p)))
    }

    /// The picture as Ken Burns shows it at a moment: zoomed in on a window of it and moved so
    /// that window fills the picture's own extent. The extent never changes, so the item's box
    /// stays put while the picture moves smoothly inside it.
    ///
    /// Not a crop of the window: Core Image rounds a crop out to whole pixels, so its size
    /// jumped a pixel from frame to frame and the picture shook (and could fall a pixel short
    /// of its box, a thin border). A transform moves by fractions of a pixel.
    static func kenBurns(_ image: CIImage, _ kenBurns: KenBurns, progress: Double) -> CIImage {
        let e = image.extent
        let f = kenBurns.frame(at: progress)
        guard f.scale > 1, e.width.isFinite, e.height.isFinite else { return image }
        let w = e.width / f.scale, h = e.height / f.scale
        // The window's corner; focusY runs down from the top, Core Image's y runs up.
        let wx = e.minX + (e.width - w) * f.focusX, wy = e.minY + (e.height - h) * (1 - f.focusY)
        // Edge pixels repeated outwards first, so smoothing at the border has nothing
        // see-through to blend in.
        return image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -wx, y: -wy)
                .concatenating(CGAffineTransform(scaleX: f.scale, y: f.scale))
                .concatenating(CGAffineTransform(translationX: e.minX, y: e.minY)))
            .cropped(to: e)
    }

    /// A picture cut to its shape's box (centred) and given rounded corners: outside them it's
    /// see-through.
    static func shaped(_ image: CIImage, _ shape: PictureShape) -> CIImage {
        var picture = image
        var e = picture.extent
        if let aspect = shape.aspect, aspect > 0 {
            if e.height / e.width > aspect {
                let h = e.width * aspect
                e = CGRect(x: e.minX, y: e.midY - h / 2, width: e.width, height: h)
            } else {
                let w = e.height / aspect
                e = CGRect(x: e.midX - w / 2, y: e.minY, width: w, height: e.height)
            }
            picture = picture.cropped(to: e)
        }
        let radius = shape.corners * min(e.width, e.height)
        if shape.corners > 0 {
            // A white rounded rectangle as the mask: the picture shows where it's white.
            guard let maskImage = roundedBox(e, radius: radius, colour: .white) else { return picture }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = picture
            blend.backgroundImage = CIImage.empty()
            blend.maskImage = maskImage
            picture = blend.outputImage?.cropped(to: e) ?? picture
        }
        // A ring: the shape filled with its colour, minus the same shape a little smaller,
        // drawn over the picture's edge (inside it, so the bubble's size doesn't change).
        if let ring = shape.ring {
            let width = max(1, ring.width * min(e.width, e.height))
            if let outer = roundedBox(e, radius: radius, colour: CIColor(cgColor: CaptionRenderer.color(ring.colour))),
               let inner = roundedBox(e.insetBy(dx: width, dy: width), radius: max(0, radius - width), colour: .white) {
                let band = outer.applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: inner])
                picture = band.composited(over: picture).cropped(to: e)
            }
        }
        return picture
    }

    private static func roundedBox(_ rect: CGRect, radius: Double, colour: CIColor) -> CIImage? {
        let box = CIFilter.roundedRectangleGenerator()
        box.extent = rect
        box.radius = Float(radius)
        box.color = colour
        return box.outputImage
    }
}

/// Green-screen removal (FX-003) with a colour cube: a lookup table that gives every colour a
/// new colour and transparency. Colours close to the key hue (and saturated enough to be the
/// screen, not a grey or a skin tone) become transparent, with a soft edge; green light
/// spilling onto the edges of what's kept is toned down. Built once per key setting.
nonisolated enum ChromaKeyFilter {
    private static let size = 64
    private static let cubes = OSAllocatedUnfairLock(initialState: [ChromaKey: Data]())

    static func apply(_ key: ChromaKey, to image: CIImage) -> CIImage {
        let f = CIFilter.colorCubeWithColorSpace()
        f.inputImage = image
        f.cubeDimension = Float(size)
        f.cubeData = cube(for: key)
        f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        return f.outputImage ?? image
    }

    private static func cube(for key: ChromaKey) -> Data {
        if let data = cubes.withLock({ $0[key] }) { return data }
        var values = [Float](repeating: 0, count: size * size * size * 4)
        var i = 0
        // The cube is ordered blue (slowest), green, red (fastest).
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    var rgb = (Float(r), Float(g), Float(b))
                    rgb = (rgb.0 / Float(size - 1), rgb.1 / Float(size - 1), rgb.2 / Float(size - 1))
                    let (hue, sat, val) = hsv(rgb.0, rgb.1, rgb.2)
                    var distance = abs(hue - Float(key.hue))
                    if distance > 180 { distance = 360 - distance }
                    // How much this looks like the screen: 1 inside the range, fading to 0
                    // over the last 12°, and only for saturated, not-too-dark colours.
                    let inHue = min(1, max(0, (Float(key.range) - distance) / 12 + 0.5))
                    let saturated = min(1, max(0, (sat - 0.22) / 0.15))
                    let bright = min(1, max(0, (val - 0.12) / 0.1))
                    let screen = inHue * saturated * bright
                    let alpha = 1 - screen
                    // Spill: near-key colours that stay keep less of the key's green.
                    var (red, green, blue) = rgb
                    if distance < Float(key.range) + 30 {
                        let limit = max(red, blue)
                        if green > limit { green = limit + (green - limit) * 0.35 }
                    }
                    // Premultiplied, as Core Image expects.
                    values[i] = red * alpha; values[i + 1] = green * alpha; values[i + 2] = blue * alpha; values[i + 3] = alpha
                    i += 4
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        cubes.withLock { $0[key] = data }
        return data
    }

    /// Hue in degrees (0–360), saturation and value (0–1).
    private static func hsv(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let maxV = max(r, g, b), minV = min(r, g, b), d = maxV - minV
        guard d > 0.0001 else { return (0, 0, maxV) }
        var h: Float
        if maxV == r { h = (g - b) / d }
        else if maxV == g { h = 2 + (b - r) / d }
        else { h = 4 + (r - g) / d }
        h *= 60
        if h < 0 { h += 360 }
        return (h, d / maxV, maxV)
    }
}
