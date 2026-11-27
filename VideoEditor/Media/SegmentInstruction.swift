import AVFoundation
import EditorCore

/// Tells the compositor how to draw one stretch of the timeline (one spine segment).
///
/// AVFoundation asks the video composition which instruction covers each frame and hands it
/// to the compositor with the frame request. Everything the compositor needs for that
/// segment travels in here, so the compositor itself holds no edit state. Rebuilding the
/// composition after an edit therefore always shows the new edit, even while paused
/// (spike gotcha 6).
final class SegmentInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    /// The composition track to read the picture from (kCMPersistentTrackID_Invalid = no video).
    let trackID: CMPersistentTrackID
    /// The segment's zoom, if any (QUICK-006).
    let zoom: Zoom?
    /// Rotation stored in the file (iPhone portrait videos are stored sideways).
    let orientation: CGImagePropertyOrientation
    /// Captions to draw on top (export only; the preview draws them as views so they can be
    /// selected and dragged).
    let captions: CaptionOverlays?

    // Required by the protocol.
    let enablePostProcessing = false
    /// true: the picture can change even when the source frame doesn't (zoom easing), so
    /// AVFoundation must not reuse the previous output frame.
    let containsTweening = true
    var requiredSourceTrackIDs: [NSValue]? {
        trackID == kCMPersistentTrackID_Invalid ? [] : [NSNumber(value: trackID)]
    }
    /// Invalid = never skip the compositor, even if a frame would come out unchanged.
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, zoom: Zoom?, orientation: CGImagePropertyOrientation,
         captions: CaptionOverlays? = nil) {
        self.captions = captions
        self.timeRange = timeRange
        self.trackID = trackID
        self.zoom = zoom
        self.orientation = orientation
    }

    /// Zoom amount at a moment of the segment: eases from 100% to the target over
    /// `easeSeconds` from the start of the segment (smoothstep, so it starts and ends gently).
    func zoomAmount(at time: CMTime) -> Double {
        guard let zoom else { return 1 }
        let elapsed = (time - timeRange.start).seconds
        guard zoom.easeSeconds > 0, elapsed < zoom.easeSeconds else { return zoom.amount }
        let p = max(0, elapsed / zoom.easeSeconds)
        let eased = p * p * (3 - 2 * p)
        return 1 + (zoom.amount - 1) * eased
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
