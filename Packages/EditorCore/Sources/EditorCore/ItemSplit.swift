import Foundation

/// Splitting a sound or video on a layer in two (e.g. a voiceover, or a take's computer
/// sound), so its parts can be deleted or moved on their own without touching the scenes
/// under them.
extension ResolvedVideo {
    /// The two halves of `item` cut at `time` (a timeline time inside it), or nil if it can't be
    /// split there: only sounds and videos on layers, and not within 0.05 s of an end.
    ///
    /// The first half keeps the item's ID, start and fade-in; the second gets a new ID, the end
    /// and the fade-out, and starts that much further into the file (`mediaOffset`), so
    /// together they play exactly as before. Both halves meet at the same place, attached to
    /// the speech there like any item.
    ///
    /// An item locked to its take (a camera or computer sound, `speechSync`) is split by its
    /// lock instead: the first half keeps the part of the recording before the playhead, the
    /// second the part after, and both stay locked, so they still follow every cut in the take.
    public func split(_ item: Item, at time: Double) -> (first: Item, second: Item)? {
        guard case .media = item.content else { return nil }
        if let sync = item.speechSync, !sync.isEmpty { return splitLocked(item, sync, at: time) }
        guard let range = itemTimes[item.id],
              time > range.start + 0.05, time < range.end - 0.05 else { return nil }
        // An item at a fixed time (e.g. music from 0:00) stays at fixed times.
        let cut = anchor(at: time, keepingKindOf: item.start)
        var second = item.starting(at: cut, skipping: time - range.start)
        second.id = ItemID()
        return (item.ending(at: cut), second)
    }

    /// Splits a locked item where `time` falls in its recording (see `split`).
    private func splitLocked(_ item: Item, _ sync: [SyncSpan], at time: Double) -> (first: Item, second: Item)? {
        let pieces = lockedPieces[item.id] ?? []
        // Something must be left on the timeline on both sides of the split.
        guard pieces.contains(where: { $0.timeline.start < time - 0.05 }),
              pieces.contains(where: { $0.timeline.end > time + 0.05 }),
              // The piece under the playhead (at a cut between two pieces: the later one).
              let piece = pieces.last(where: { $0.timeline.start <= time && time < $0.timeline.end })
        else { return nil }
        // Where in the recording the split is.
        let r = piece.recordingStart + (time - piece.timeline.start)
        var before: [SyncSpan] = [], after: [SyncSpan] = []
        for span in sync {
            if span.recording.end <= r { before.append(span); continue }
            if span.recording.start >= r { after.append(span); continue }
            // The span runs across the split: cut it in two (recording and take run at the same speed).
            let k = r - span.recording.start
            before.append(SyncSpan(recording: TimeRange(span.recording.start, r), source: span.source,
                                   sourceRange: TimeRange(span.sourceRange.start, span.sourceRange.start + k)))
            after.append(SyncSpan(recording: TimeRange(r, span.recording.end), source: span.source,
                                  sourceRange: TimeRange(span.sourceRange.start + k, span.sourceRange.end)))
        }
        guard !before.isEmpty, !after.isEmpty else { return nil }
        var first = item, second = item
        second.id = ItemID()
        first.speechSync = before
        second.speechSync = after
        first.fadeOut = nil
        second.fadeIn = nil
        return (first, second)
    }
}

extension Item {
    /// The item cut short to end at `end`. Its fade-out goes (the sound now stops part-way).
    func ending(at end: Anchor) -> Item {
        var item = self
        item.end = end
        item.fadeOut = nil
        return item
    }

    /// The item with its start cut off: it starts at `start`, `seconds` further into its file.
    /// Its fade-in goes (it now starts part-way). Keeps its ID: give it a new one if the
    /// first part stays too.
    func starting(at start: Anchor, skipping seconds: Double) -> Item {
        var item = self
        item.start = start
        item.mediaOffset = (mediaOffset ?? 0) + seconds
        item.fadeIn = nil
        return item
    }
}
