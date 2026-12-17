import AVFoundation
import CoreImage
import EditorCore

/// Tells the compositor how to draw one stretch of the timeline (part of one spine segment).
///
/// AVFoundation asks the video composition which instruction covers each frame and hands it
/// to the compositor with the frame request. Everything the compositor needs for that
/// stretch travels in here, so the compositor itself holds no edit state. Rebuilding the
/// composition after an edit therefore always shows the new edit, even while paused
/// (spike gotcha 6).
final class SegmentInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    /// One recording's picture: where to read it and how to frame it.
    struct Picture {
        /// The composition track to read from (kCMPersistentTrackID_Invalid = no video: black).
        let trackID: CMPersistentTrackID
        /// The segment's zoom, if any (QUICK-006).
        let zoom: Zoom?
        /// Rotation stored in the file (iPhone portrait videos are stored sideways).
        let orientation: CGImagePropertyOrientation
        /// Where its scene starts on the timeline: the zoom eases in from here.
        let segmentStart: CMTime
        /// A still image (a photo as a scene) instead of a track.
        var still: CIImage? = nil
        /// The scene's slow zoom or pan (FX-004), running across `scene` (composition time).
        var kenBurns: KenBurns? = nil
        var scene: CMTimeRange = .zero
        /// A vertical Short's crop (SHORT-004): set by hand for the scene, or following the
        /// speaker's face. nil = centred.
        var crop: Crop? = nil
        /// Shown whole (black around it) when it's a very different shape from a landscape
        /// frame, e.g. a recording of one window. (Otherwise pictures fill the frame.)
        var fitsOddShape = false
        /// Background blur (FX-001): its strength (pixels of a 1080p picture), or nil for none.
        var blur: Double? = nil
        /// The recording's prepared outlines for the blur (nil until they're made), and how to
        /// turn composition time into time in the recording: × `sourceRate` (2 at double speed;
        /// 1 normally), plus `sourceOffset`.
        var masks: MaskStore? = nil
        var sourceOffset: Double = 0
        var sourceRate: Double = 1
        /// The recording's time at composition time `time`.
        func sourceTime(_ time: CMTime) -> Double { time.seconds * sourceRate + sourceOffset }
        /// Colour adjustment (FX-002), or nil for none.
        var color: ColorAdjust? = nil
        /// What shows around it when it's shown whole (REC-012); nil = black.
        var background: SceneBackground? = nil

        struct Crop {
            /// Set by hand: the point of the picture kept in the middle (0…1 across).
            var fixed: Double?
            /// Else the face path of the recording, and how to turn composition time into
            /// recording time (composition time × `sourceRate` + `sourceOffset`).
            var track: FaceTrack?
            var sourceOffset: Double
            var sourceRate: Double = 1
        }

        /// Which point of the picture (0…1 across) stays in the middle of the frame at a moment.
        func cropX(at time: CMTime) -> Double? {
            guard let crop else { return nil }
            if let fixed = crop.fixed { return fixed }
            return crop.track?.x(at: time.seconds * crop.sourceRate + crop.sourceOffset)
        }

        /// How to frame the picture at a moment: the zoom, and with Ken Burns, which part of
        /// the picture shows (0…1 from the left/top edge; nil = zoom towards the zoom centre).
        func framing(at time: CMTime) -> (zoom: Double, focus: CGPoint?) {
            guard let kenBurns else { return (zoomAmount(at: time), nil) }
            let d = scene.duration.seconds
            let f = kenBurns.frame(at: d > 0 ? (time - scene.start).seconds / d : 0)
            return (f.scale * zoomAmount(at: time), CGPoint(x: f.focusX, y: f.focusY))
        }

        /// Zoom amount at a moment: eases from 100% to the target over `easeSeconds` from the
        /// start of the segment (smoothstep, so it starts and ends gently).
        func zoomAmount(at time: CMTime) -> Double {
            guard let zoom else { return 1 }
            let elapsed = (time - segmentStart).seconds
            guard zoom.easeSeconds > 0, elapsed < zoom.easeSeconds else { return zoom.amount }
            let p = max(0, elapsed / zoom.easeSeconds)
            let eased = p * p * (3 - 2 * p)
            return 1 + (zoom.amount - 1) * eased
        }
    }

    /// A crossfade in progress (OVL-003): a second picture, read from the second video track,
    /// that fades with the main one across `window`.
    struct Blend {
        let picture: Picture
        /// The whole crossfade.
        let window: CMTimeRange
        /// true: the second picture is the scene coming in (the main one is going out).
        let incomingIsSecond: Bool
        /// Crossfade or cross zoom.
        let kind: Transition.Kind

        /// 0 at the start of the window (all outgoing) … 1 at its end (all incoming).
        func progress(at time: CMTime) -> Double {
            let d = window.duration.seconds
            guard d > 0 else { return 1 }
            return min(1, max(0, (time - window.start).seconds / d))
        }
    }

    let timeRange: CMTimeRange
    /// The main picture (nil = black).
    let main: Picture?
    let blend: Blend?
    /// Videos and images on layers, drawn over the scene.
    let layers: LayerOverlays?
    /// Captions to draw on top (export only; the preview draws them as views so they can be
    /// selected and dragged).
    let captions: CaptionOverlays?

    // Required by the protocol.
    let enablePostProcessing = false
    /// true: the picture can change even when the source frame doesn't (zoom easing, fades),
    /// so AVFoundation must not reuse the previous output frame.
    let containsTweening = true
    var requiredSourceTrackIDs: [NSValue]? {
        layerTrackIDs.map { NSNumber(value: $0) }
            + [main?.trackID, blend?.picture.trackID].compactMap { $0 }
                .filter { $0 != kCMPersistentTrackID_Invalid }
                .map { NSNumber(value: $0) }
    }
    /// Invalid = never skip the compositor, even if a frame would come out unchanged.
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    /// Layer video tracks that play during this instruction.
    private let layerTrackIDs: [CMPersistentTrackID]

    init(timeRange: CMTimeRange, main: Picture?, blend: Blend? = nil, layers: LayerOverlays? = nil,
         captions: CaptionOverlays? = nil) {
        self.timeRange = timeRange
        self.main = main
        self.blend = blend
        self.layers = layers
        self.captions = captions
        layerTrackIDs = layers?.trackIDs(overlapping: timeRange) ?? []
    }
}

nonisolated extension CGImagePropertyOrientation {
    /// Converts a track's `preferredTransform` (a rotation) into an image orientation that Core
    /// Image can apply with `oriented(_:)`.
    init(transform t: CGAffineTransform) {
        let degrees = (atan2(t.b, t.a) * 180 / .pi).rounded()
        switch degrees {
        case 90: self = .right
        case 180, -180: self = .down
        case -90: self = .left
        default: self = .up
        }
    }
}
