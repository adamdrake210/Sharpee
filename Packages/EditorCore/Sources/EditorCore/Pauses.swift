import Foundation

/// A quiet stretch in the edited video that the pause tools may shorten (EDIT-003 to 006).
public struct TimelinePause: Sendable, Hashable {
    /// Where it is on the timeline.
    public var time: TimeRange
    /// The same stretch in the recording.
    public var source: SourceID
    public var sourceRange: TimeRange
    /// Index of the spine segment it lies in.
    public var segmentIndex: Int
    /// The last kept word before it (nil before the first word). Identifies the transcript
    /// gap it belongs to.
    public var afterWord: WordID?

    /// Its length as heard between two words, i.e. including the pad left next to speech
    /// on both sides. This is what the transcript's gap pills show and what the pause tools'
    /// settings mean ("longer than 1 s", "shorten to 0.3 s").
    public var length: Double { time.duration + 2 * WordTiming.pad }
}

/// Finding and shortening pauses.
///
/// A pause is a stretch the *audio* shows is quiet (`Transcript.pauses`), minus a small pad
/// next to speech, and never overlapping a transcribed word. Shortening removes its middle,
/// so the words on both sides keep their natural lead-in and tail. Because only quiet time is
/// ever removed, the tools can't clip speech, even where whisper's word times are off or a
/// sound wasn't transcribed (EDIT-005).
public enum Pauses {
    /// - Parameter resolved: the video already resolved, if the caller has it.
    public static func find(project: Project, video: Video, resolved: ResolvedVideo? = nil) -> [TimelinePause] {
        let resolved = resolved ?? ResolvedVideo(project: project, video: video)
        // Kept words in play order with their timeline end, for "which word is before it".
        let kept: [(end: Double, id: WordID)] = resolved.keptWords.compactMap { id in
            resolved.wordTimes[id].map { ($0.end, id) }
        }
        var out: [TimelinePause] = []
        for placed in resolved.segments {
            let seg = placed.segment
            guard seg.hold == nil, let transcript = project.transcript(for: seg.source), !transcript.pauses.isEmpty else { continue }
            let words = transcript.words
            for p in transcript.pauses where p.overlaps(seg.range) {
                var a = max(p.start + WordTiming.pad, seg.range.start)
                var b = min(p.end - WordTiming.pad, seg.range.end)
                guard b - a > 0.02 else { continue }
                // Stay clear of words (normally already true after WordTiming.refine).
                var i = firstWord(endingAfter: a, in: words)
                while i < words.count && words[i].range.start < b {
                    let w = words[i].range
                    if (w.start + w.end) / 2 < (a + b) / 2 { a = max(a, w.end) } else { b = min(b, w.start) }
                    i += 1
                }
                guard b - a > 0.02 else { continue }
                let time = TimeRange(placed.timelineTime(forSource: a), placed.timelineTime(forSource: b))
                // The last kept word ending before it (binary search: kept words are in order).
                var lo = 0, hi = kept.count
                while lo < hi {
                    let m = (lo + hi) / 2
                    if kept[m].end <= time.start + 0.001 { lo = m + 1 } else { hi = m }
                }
                let before = lo > 0 ? kept[lo - 1].id : nil
                out.append(TimelinePause(time: time, source: seg.source, sourceRange: TimeRange(a, b),
                                         segmentIndex: placed.index, afterWord: before))
            }
        }
        return out
    }

    /// Shortens each pause to `length` seconds as heard (`TimelinePause.length`) by removing
    /// its middle. Pauses already that short are left alone. 0 leaves just the pads.
    static func shorten(_ pauses: [TimelinePause], to length: Double, in video: inout Video, project: Project) {
        let quiet = max(0, length - 2 * WordTiming.pad)     // quiet time to keep
        // Source ranges to remove, per segment.
        var removals: [Int: [TimeRange]] = [:]
        for p in pauses {
            // In recording seconds: at 2× speed, 0.3 s heard is 0.6 s of the recording.
            let rate = video.spine.indices.contains(p.segmentIndex) ? video.spine[p.segmentIndex].rate : 1
            guard p.sourceRange.duration > quiet * rate + 0.001 else { continue }
            let keep = quiet * rate / 2
            removals[p.segmentIndex, default: []].append(TimeRange(p.sourceRange.start + keep, p.sourceRange.end - keep))
        }
        var spine: [Segment] = []
        for (index, segment) in video.spine.enumerated() {
            guard let cuts = removals[index]?.sorted(by: { $0.start < $1.start }) else { spine.append(segment); continue }
            var piece = segment
            for cut in cuts {
                var before = piece
                before.range.end = cut.start
                spine.append(before)
                // The rest is a new piece (like any other cut).
                piece = piece.continuation()
                piece.range.start = cut.end
            }
            spine.append(piece)
        }
        video.spine = Spine.tidy(spine)
    }

    /// Index of the first word whose end is after `t` (binary search; words are in order).
    static func firstWord(endingAfter t: Double, in words: [Word]) -> Int {
        var lo = 0, hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].range.end <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
