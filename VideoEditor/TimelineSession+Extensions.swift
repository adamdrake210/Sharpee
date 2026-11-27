import Foundation
import EditorCore

/// Small helpers the timeline needs on the session: counting cuts and gaps, and jumping
/// the playhead between them (⌥← / ⌥→ and the header counter).
extension EditorSession {
    /// Cut markers and gaps on the timeline (the same ones the transcript shows).
    var timelineCutsAndGaps: (cuts: [Double], gaps: [TimeRange]) {
        TimelineData.cutsAndGaps(resolved: resolved, tokens: scriptTokens)
    }

    /// Every place ⌥← / ⌥→ stops: each cut, and the start of each gap. Sorted.
    var timelineStops: [Double] {
        let (cuts, gaps) = timelineCutsAndGaps
        return (cuts + gaps.map(\.start)).sorted()
    }

    /// ⌥→ / clicking the counter: the next cut or gap after the playhead (wraps to the first).
    func jumpToNextCutOrGap() {
        let stops = timelineStops
        guard let first = stops.first else { return }
        seek(to: stops.first { $0 > playhead + 0.01 } ?? first)
    }

    /// ⌥←: the previous cut or gap before the playhead (wraps to the last).
    func jumpToPreviousCutOrGap() {
        let stops = timelineStops
        guard let last = stops.last else { return }
        seek(to: stops.last { $0 < playhead - 0.01 } ?? last)
    }

    /// The timeline span of the selected words, if words are selected (handoff §6.2).
    var selectedWordSpan: TimeRange? {
        guard case .words(let a, let b) = selection,
              let ra = resolved.wordTimes[a], let rb = resolved.wordTimes[b] else { return nil }
        return TimeRange(min(ra.start, rb.start), max(ra.end, rb.end))
    }

    /// The selected timeline range, if a range is selected.
    var selectedRange: TimeRange? {
        if case .range(let r) = selection { return r }
        return nil
    }

    /// Trims a clip (spine segment) to a new stretch of its recording. One undo step.
    func trimSegment(_ id: SegmentID, to range: TimeRange) {
        perform(.trimSegment(videoID, id, range), label: "Trim clip")
    }

    /// The timeline span of a selected gap.
    var selectedGapSpan: TimeRange? {
        guard case .gap(let word) = selection, let w = resolved.wordTimes[word] else { return nil }
        return timelineCutsAndGaps.gaps.first { abs($0.start - w.end) < 0.001 }
    }
}
