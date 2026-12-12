import Foundation

/// Copies of stretches of a video's own footage, put in again elsewhere (AI-003): e.g. a
/// "coming up" teaser of three short moments at the start of the video.
public enum Clips {
    /// The pieces that play `range` (timeline time of `resolved`'s video), as one new scene of
    /// repeats: fresh ids, the video's cuts, zooms and volumes inside the stretch kept.
    public static func pieces(_ range: TimeRange, from resolved: ResolvedVideo) -> [Segment] {
        var pieces: [Segment] = []
        for placed in resolved.segments {
            let start = max(range.start, placed.timeline.start), end = min(range.end, placed.timeline.end)
            guard end - start > 0.05 else { continue }
            var piece = placed.segment
            piece.id = SegmentID()
            if piece.hold != nil { piece.hold = end - start }    // a freeze frame: part of its hold
            else { piece.range = TimeRange(placed.sourceTime(forTimeline: start), placed.sourceTime(forTimeline: end)) }
            let keepsStart = abs(start - placed.timeline.start) < 0.001 && !pieces.isEmpty
            piece.startsScene = pieces.isEmpty || (keepsStart && resolved.video.startsScene(placed.index))
            if pieces.isEmpty || !keepsStart { piece.transition = nil }
            piece.isRepeat = true
            pieces.append(piece)
        }
        return pieces
    }

    /// The edit that puts copies of `ranges` (in this order) into the video one after another,
    /// starting at `time`, each as its own scene.
    public static func insertOperations(_ ranges: [TimeRange], at time: Double, video videoID: VideoID,
                                        project: Project) -> [EditOperation] {
        guard let video = project.video(videoID) else { return [] }
        let resolved = ResolvedVideo(project: project, video: video)
        var at = max(0, min(time, resolved.duration))
        var ops: [EditOperation] = []
        for range in ranges {
            let pieces = Self.pieces(range, from: resolved)
            guard !pieces.isEmpty else { continue }
            ops.append(.insertScenes(videoID, pieces, at: at, transitionOut: nil))
            at += pieces.reduce(0) { $0 + $1.range.duration }
        }
        return ops
    }
}
