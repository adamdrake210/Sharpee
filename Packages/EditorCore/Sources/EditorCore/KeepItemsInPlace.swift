import Foundation

/// Items hang from words (design doc §3.3): "start of this word, plus 25 s". When an edit cuts
/// the word an item hangs from, the item used to move to the next word of the same recording
/// that's still in the video, or to 0:00 if there was none, so a camera take hanging from a
/// word in a 0.04 s sliver collapsed to nothing when the sliver was cut (2026-12-23).
///
/// Now, after an edit that cuts, each end of an item whose word has gone is pinned again to
/// the same moment of the footage in the edited video; an end that was in the part cut out goes
/// to where the cut is. An item that was wholly inside the cut keeps the old behaviour.
public enum KeepItemsInPlace {
    /// The `updateItem` operations that keep items in place after `before` became `after`
    /// (empty when nothing hung from a cut word). Only the `videos` that were cut are looked at.
    public static func operations(before: Project, after: Project, videos: Set<VideoID>) -> [EditOperation] {
        var ops: [EditOperation] = []
        for id in videos {
            guard let old = before.video(id), let new = after.video(id),
                  new.layers.contains(where: { $0.items.contains(where: hangsFromWords) }) else { continue }
            let was = ResolvedVideo(project: before, video: old)
            let now = ResolvedVideo(project: after, video: new)
            for item in new.layers.flatMap(\.items) where hangsFromWords(item) {
                guard let times = was.itemTimes[item.id] else { continue }
                let startLost = lost(item.start, was: was, now: now)
                let endLost = lost(item.end, was: was, now: now)
                guard startLost || endLost else { continue }
                let start = now.sameMoment(as: times.start, in: was)
                let end = now.sameMoment(as: times.end, in: was)
                // Wholly inside what was cut: as before (it moves to the next word).
                if start == nil && end == nil { continue }
                var fixed = item
                if startLost { fixed.start = now.anchor(at: start ?? now.cutPoint(at: times.start, in: was), keepingKindOf: item.start) }
                if endLost { fixed.end = now.anchor(at: end ?? now.cutPoint(at: times.end, in: was), keepingKindOf: item.end) }
                if fixed != item { ops.append(.updateItem(id, fixed)) }
            }
        }
        return ops
    }

    /// An ordinary item placed by its words (not a screen share locked to speech).
    private static func hangsFromWords(_ item: Item) -> Bool {
        guard item.speechSync?.isEmpty ?? true else { return false }
        if case .word = item.start { return true }
        if case .word = item.end { return true }
        return false
    }

    /// The anchor's word was in the video and has been cut.
    private static func lost(_ anchor: Anchor, was: ResolvedVideo, now: ResolvedVideo) -> Bool {
        guard case .word(let word, _, _) = anchor else { return false }
        return was.wordTimes[word] != nil && now.wordTimes[word] == nil
    }
}

extension EditOperation {
    /// The video an edit can cut footage (and words) out of; nil for edits that never cut.
    var cutsVideo: VideoID? {
        switch self {
        case .deleteWords(let v, _, _), .deleteRange(let v, _), .trimSegment(let v, _, _),
             .shortenPauses(let v, _, _), .shortenPausesAfter(let v, _, _), .tightenGaps(let v, _, _),
             .replaceScene(let v, _, _):
            v
        default:
            nil
        }
    }
}

extension ResolvedVideo {
    /// Where the moment at timeline time `t` of `before` (the same video before an edit) is
    /// now: the same moment of the same recording, or nil if it was cut. A recording shown
    /// twice: the place nearest `t`.
    func sameMoment(as t: Double, in before: ResolvedVideo) -> Double? {
        guard let placed = before.segment(at: t), placed.segment.hold == nil else { return nil }
        let s = placed.sourceTime(forTimeline: min(t, placed.timeline.end))
        return segments
            .filter { $0.segment.source == placed.segment.source && $0.segment.hold == nil
                && s >= $0.segment.range.start - 0.0005 && s <= $0.segment.range.end + 0.0005 }
            .map { $0.timelineTime(forSource: min(max(s, $0.segment.range.start), $0.segment.range.end)) }
            .min { abs($0 - t) < abs($1 - t) }
    }

    /// Where the cut is that took out the moment at `t` of `before`: the first moment after it
    /// that's still in the video (the end of the video if none is).
    func cutPoint(at t: Double, in before: ResolvedVideo) -> Double {
        for placed in before.segments where placed.timeline.end > t && placed.segment.hold == nil {
            let from = placed.timeline.contains(t) ? placed.sourceTime(forTimeline: t) : placed.segment.range.start
            let pieces = segments.filter { $0.segment.source == placed.segment.source && $0.segment.hold == nil
                && $0.segment.range.end > from && $0.segment.range.start < placed.segment.range.end }
            if let first = pieces.min(by: { max($0.segment.range.start, from) < max($1.segment.range.start, from) }) {
                return first.timelineTime(forSource: max(first.segment.range.start, from))
            }
        }
        return duration
    }
}
