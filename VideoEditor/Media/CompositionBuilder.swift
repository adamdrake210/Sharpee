import AVFoundation
import EditorCore

/// A source file opened for playback, with the facts the composition needs. Loading these
/// takes a moment (AVFoundation reads the file's headers), so it's done once per file.
nonisolated struct LoadedSource {
    let asset: AVURLAsset
    let video: AVAssetTrack?
    let audio: AVAssetTrack?
    let orientation: CGImagePropertyOrientation
    /// e.g. 1/30 s. Snapped to a standard rate (see `standardFrameDuration`).
    let frameDuration: CMTime

    static func load(_ url: URL) async throws -> LoadedSource {
        // Precise timing: needed for frame-accurate seeks and exact durations.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        var orientation = CGImagePropertyOrientation.up
        var frameDuration = CMTime(value: 1, timescale: 30)
        if let video {
            let (transform, fps, minFrame) = try await video.load(.preferredTransform, .nominalFrameRate, .minFrameDuration)
            orientation = CGImagePropertyOrientation(transform: transform)
            frameDuration = standardFrameDuration(fps: Double(fps)) ?? (minFrame.isValid && minFrame.seconds > 0 ? minFrame : frameDuration)
        }
        return LoadedSource(asset: asset, video: video, audio: audio, orientation: orientation, frameDuration: frameDuration)
    }

    /// The file's frame rate is an average (e.g. 30.002 for joined iPhone clips), but the
    /// composition needs the exact rate, so snap to the nearest standard one.
    static func standardFrameDuration(fps: Double) -> CMTime? {
        let standard: [(Double, CMTime)] = [
            (23.976, CMTime(value: 1001, timescale: 24000)), (24, CMTime(value: 1, timescale: 24)),
            (25, CMTime(value: 1, timescale: 25)), (29.97, CMTime(value: 1001, timescale: 30000)),
            (30, CMTime(value: 1, timescale: 30)), (50, CMTime(value: 1, timescale: 50)),
            (59.94, CMTime(value: 1001, timescale: 60000)), (60, CMTime(value: 1, timescale: 60)),
        ]
        guard let best = standard.min(by: { abs($0.0 - fps) < abs($1.0 - fps) }),
              abs(best.0 - fps) < 0.05 else { return nil }
        return best.1
    }
}

nonisolated enum CompositionBuilder {
    /// Turns the edit into something AVPlayer can play: an `AVMutableComposition` that lists
    /// which stretch of which file plays when (no media is copied), and a video composition
    /// that sends every frame through `VideoCompositor`.
    ///
    /// Segments whose file is missing play as black silence, so the timing still matches.
    /// `captions` are drawn into the picture (for export).
    static func build(_ resolved: ResolvedVideo, sources: [SourceID: LoadedSource],
                      captions: CaptionOverlays? = nil) throws
        -> (AVMutableComposition, AVMutableVideoComposition)
    {
        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        guard let videoTrack, let audioTrack else { throw NSError(domain: "CompositionBuilder", code: 1) }

        var instructions: [SegmentInstruction] = []
        var cursor = CMTime.zero
        var frameDuration: CMTime?

        for placed in resolved.segments {
            let seg = placed.segment
            // Times as CMTime with a fine timescale. The same values are used for the track
            // and the instruction, so the instructions tile the timeline exactly.
            let start = CMTime(seconds: seg.range.start, preferredTimescale: 600_000)
            let duration = CMTime(seconds: seg.range.duration, preferredTimescale: 600_000)
            guard duration > .zero else { continue }
            let range = CMTimeRange(start: start, duration: duration)
            let file = sources[seg.source]

            // insertTimeRange doesn't copy anything; it records "this part of the timeline
            // comes from that part of the file".
            if let v = file?.video { try videoTrack.insertTimeRange(range, of: v, at: cursor) }
            else { videoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: duration)) }
            if let a = file?.audio { try audioTrack.insertTimeRange(range, of: a, at: cursor) }
            else { audioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: duration)) }

            instructions.append(SegmentInstruction(
                timeRange: CMTimeRange(start: cursor, duration: duration),
                trackID: file?.video == nil ? kCMPersistentTrackID_Invalid : videoTrack.trackID,
                zoom: seg.zoom,
                orientation: file?.orientation ?? .up,
                captions: captions))
            if frameDuration == nil, file?.video != nil { frameDuration = file?.frameDuration }
            cursor = cursor + duration
        }

        // AVMutableVideoComposition is deprecated in macOS 26 in favour of
        // AVVideoComposition.Configuration, but still works (spike gotcha 11).
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = VideoCompositor.self
        videoComposition.renderSize = CGSize(width: resolved.video.canvas.width, height: resolved.video.canvas.height)
        // The output frame rate follows the first recording (EXP-001).
        videoComposition.frameDuration = frameDuration ?? CMTime(value: 1, timescale: 30)
        // Colour properties stay unset on purpose: the compositor receives the source's own
        // HDR frames and tone-maps them itself (spike gotcha 1).
        videoComposition.instructions = instructions
        return (composition, videoComposition)
    }
}
