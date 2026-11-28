import Foundation

/// Making a Short from the long-form video (SHORT-001, SHORT-005): a new vertical video in
/// the same project that plays chosen stretches of the edited long-form.
///
/// The Short is built from the long-form's *edit*, so its cuts, removed pauses, zooms and
/// volumes carry over, and the transcript (with every word fixed) is shared. Titles, images,
/// music and captions over those stretches come along; after that the two videos are edited
/// independently (PROJ-003).
public enum Shorts {
    /// A Short playing `ranges` (timeline times of `resolved`'s video) one after another.
    public static func make(from resolved: ResolvedVideo, ranges: [TimeRange], name: String) -> Video {
        let ranges = ranges.map { TimeRange(max(0, $0.start), min(resolved.duration, $0.end)) }
            .filter { $0.duration > 0.05 }.sorted { $0.start < $1.start }
        var short = Video(name: name, kind: .short, canvas: .portrait)
        let long = resolved.video

        // 1. The spine: the long-form's pieces, clipped to each stretch.
        for (r, range) in ranges.enumerated() {
            var firstOfRange = true
            for placed in resolved.segments {
                let start = max(range.start, placed.timeline.start), end = min(range.end, placed.timeline.end)
                guard end - start > 0.05 else { continue }
                var piece = placed.segment
                piece.id = SegmentID()
                piece.range = TimeRange(placed.segment.range.start + (start - placed.timeline.start),
                                        placed.segment.range.start + (end - placed.timeline.start))
                // A piece that starts where the long-form's piece starts keeps its scene start and
                // transition; the start of each stretch (after the first) begins a new scene.
                let keepsStart = abs(start - placed.timeline.start) < 0.001
                piece.startsScene = keepsStart ? long.startsScene(placed.index) : false
                if !keepsStart { piece.transition = nil }
                if firstOfRange {
                    piece.startsScene = r > 0
                    piece.transition = nil
                    firstOfRange = false
                }
                if short.spine.isEmpty { piece.startsScene = false; piece.transition = nil }
                short.spine.append(piece)
            }
        }

        // Long-form time → Short time (clamped into the nearest stretch).
        func shortTime(_ t: Double) -> Double {
            var before = 0.0
            for range in ranges {
                if t < range.start { return before }
                if t <= range.end { return before + t - range.start }
                before += range.duration
            }
            return before
        }

        // 2. Items over those stretches, with new ids. Items attached to words stay attached
        // (the words are shared); fixed-time ones are moved to the Short's times.
        for layer in long.layers {
            var copy = Layer(name: layer.name, kind: layer.kind)
            for item in layer.items {
                guard let t = resolved.itemTimes[item.id],
                      ranges.contains(where: { min($0.end, t.end) - max($0.start, t.start) > 0.05 }) else { continue }
                var new = item
                new.id = ItemID()
                if case .absolute(let s) = item.start { new.start = .absolute(shortTime(s)) }
                if case .absolute(let e) = item.end { new.end = .absolute(shortTime(e)) }
                copy.items.append(new)
            }
            if !copy.items.isEmpty { short.layers.append(copy) }
        }
        return short
    }

    /// "Short 1", "Short 2"…: the next free name.
    public static func nextName(in project: Project) -> String {
        var n = project.videos.filter { $0.kind == .short }.count + 1
        while project.videos.contains(where: { $0.name == "Short \(n)" }) { n += 1 }
        return "Short \(n)"
    }
}
