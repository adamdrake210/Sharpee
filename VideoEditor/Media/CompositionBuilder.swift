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
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }

        // Crossfades (OVL-003) need two pictures at once. During a fade the main video track
        // keeps playing the outgoing scene past the cut, and a second video track plays the
        // incoming scene from a little before its start. Neither track changes clip inside
        // the fade, so no frame is taken from the wrong side of the cut. The audio still cuts
        // straight at the cut.
        let blendTrack = resolved.transitions.isEmpty ? nil
            : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        // Per segment index: the fade into it and the fade out of it.
        var into: [Int: ResolvedVideo.PlacedTransition] = [:], outOf: [Int: ResolvedVideo.PlacedTransition] = [:]
        for t in resolved.transitions { into[t.index] = t; outOf[t.index - 1] = t }
        var blendTrackEnd = CMTime.zero

        func picture(_ placed: ResolvedVideo.PlacedSegment, track: AVMutableCompositionTrack?, start: CMTime) -> SegmentInstruction.Picture {
            let file = sources[placed.segment.source]
            let trackID = file?.video == nil ? kCMPersistentTrackID_Invalid : (track?.trackID ?? kCMPersistentTrackID_Invalid)
            return SegmentInstruction.Picture(trackID: trackID, zoom: placed.segment.zoom,
                                              orientation: file?.orientation ?? .up, segmentStart: start)
        }

        for placed in resolved.segments {
            let seg = placed.segment
            // Times as CMTime with a fine timescale. The same values are used for the tracks
            // and the instructions, so the instructions tile the timeline exactly.
            let start = time(seg.range.start)
            let duration = time(seg.range.duration)
            guard duration > .zero else { continue }
            let file = sources[seg.source]
            let end = cursor + duration

            // insertTimeRange doesn't copy anything; it records "this part of the timeline
            // comes from that part of the file".
            let range = CMTimeRange(start: start, duration: duration)
            if let a = file?.audio { try audioTrack.insertTimeRange(range, of: a, at: cursor) }
            else { audioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: duration)) }

            // The picture: shifted by any fades (its first part belongs to the previous fade,
            // and it runs on past its end into the next one).
            let fadeIn = into[placed.index].map { time($0.window.end - $0.cut) } ?? .zero
            let fadeOutBefore = outOf[placed.index].map { time($0.cut - $0.window.start) } ?? .zero
            let fadeOutAfter = outOf[placed.index].map { time($0.window.end - $0.cut) } ?? .zero
            let pictureRange = CMTimeRange(start: start + fadeIn, end: start + duration + fadeOutAfter)
            if let v = file?.video { try videoTrack.insertTimeRange(pictureRange, of: v, at: cursor + fadeIn) }
            else { videoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor + fadeIn, duration: pictureRange.duration)) }

            let main = picture(placed, track: videoTrack, start: cursor)
            let plain = CMTimeRange(start: cursor + fadeIn, end: end - fadeOutBefore)
            if plain.duration > .zero {
                instructions.append(SegmentInstruction(timeRange: plain, main: main, captions: captions))
            }

            if let t = outOf[placed.index] {
                // The fade into the next scene, across the cut at `end`.
                let window = CMTimeRange(start: end - fadeOutBefore, end: end + fadeOutAfter)
                let incoming = resolved.segments[t.index]
                if let blendTrack {
                    if window.start > blendTrackEnd {
                        blendTrack.insertEmptyTimeRange(CMTimeRange(start: blendTrackEnd, end: window.start))
                    }
                    // The incoming scene, starting `fadeOutBefore` early.
                    let incomingStart = time(incoming.segment.range.start) - fadeOutBefore
                    if let v = sources[incoming.segment.source]?.video {
                        try blendTrack.insertTimeRange(CMTimeRange(start: incomingStart, duration: window.duration),
                                                       of: v, at: window.start)
                    } else {
                        blendTrack.insertEmptyTimeRange(window)
                    }
                    blendTrackEnd = window.end
                }
                instructions.append(SegmentInstruction(
                    timeRange: window, main: main,
                    blend: .init(picture: picture(incoming, track: blendTrack, start: end), window: window,
                                 incomingIsSecond: true, kind: t.transition.kind),
                    captions: captions))
            }
            if frameDuration == nil, file?.video != nil { frameDuration = file?.frameDuration }
            cursor = end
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
