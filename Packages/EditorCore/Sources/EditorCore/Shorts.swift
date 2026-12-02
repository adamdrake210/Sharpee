import Foundation

/// Making a Short from the long-form video (SHORT-001, SHORT-005): a new vertical video in
/// the same project that plays chosen stretches of the edited long-form.
///
/// The Short is built from the long-form's *edit*, so its cuts, removed pauses, zooms and
/// volumes carry over, and the transcript (with every word fixed) is shared. Titles, images,
/// music and captions over those stretches come along; after that the two videos are edited
/// independently (PROJ-003).
public enum Shorts {
    /// A Short playing `ranges` (timeline times of `resolved`'s video) one after another, in the
    /// order given (so a strong line from later can open it as a hook).
    ///
    /// Titles and captions are moved for the vertical frame (out of the parts YouTube covers):
    /// titles to the top, captions about two thirds down, in `captionStyle` / `subtitleStyle`
    /// if given (the Shorts defaults).
    public static func make(from resolved: ResolvedVideo, ranges: [TimeRange], name: String,
                            captionStyle: CaptionStyle? = nil, subtitleStyle: CaptionStyle? = nil) -> Video {
        let ranges = ranges.map { TimeRange(max(0, $0.start), min(resolved.duration, $0.end)) }
            .filter { $0.duration > 0.05 }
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

        // Where each stretch starts in the Short.
        var position: [Double] = []
        var total = 0.0
        for range in ranges { position.append(total); total += range.duration }
        func overlaps(_ r: TimeRange, _ t: TimeRange) -> Bool { min(r.end, t.end) - max(r.start, t.start) > 0.05 }

        // 2. Items over those stretches, with new ids. Items attached to words stay attached
        // (the words are shared); fixed-time ones are moved to the Short's times.
        for layer in long.layers {
            var copy = Layer(name: layer.name, kind: layer.kind)
            for item in layer.items {
                guard let t = resolved.itemTimes[item.id],
                      ranges.contains(where: { min($0.end, t.end) - max($0.start, t.start) > 0.05 }) else { continue }
                var new = item
                new.id = ItemID()
                switch item.content {
                case .title:
                    new.transform.x = titleTransform.x; new.transform.y = titleTransform.y
                case .captions(var c):
                    new.transform = c.defaultTransform(on: short.canvas)
                    if let style = c.translateTo == nil ? captionStyle : subtitleStyle { c.style = style }
                    new.content = .captions(c)
                default: break
                }
                // Fixed times: from where it starts in the first stretch it's in, to where it ends
                // in the last one (stretches after the first in a row only if they follow on).
                let inside = ranges.indices.filter { overlaps(ranges[$0], t) }
                if let a = inside.first {
                    var b = a
                    while inside.contains(b + 1) { b += 1 }
                    if case .absolute = item.start { new.start = .absolute(position[a] + max(0, t.start - ranges[a].start)) }
                    if case .absolute = item.end { new.end = .absolute(position[b] + min(ranges[b].duration, t.end - ranges[b].start)) }
                }
                copy.items.append(new)
            }
            if !copy.items.isEmpty {
                short.layers.append(copy)
                // A transcript from a voiceover stays one in the Short.
                if long.transcriptLayer == layer.id { short.transcriptLayer = copy.id }
            }
        }
        return short
    }

    /// Where a title goes on a Short: near the top, clear of YouTube's top bar.
    public static let titleTransform = Transform(x: 0.07, y: 0.12)

    /// "Short 1", "Short 2"…: the next free name.
    public static func nextName(in project: Project) -> String {
        var n = project.videos.filter { $0.kind == .short }.count + 1
        while project.videos.contains(where: { $0.name == "Short \(n)" }) { n += 1 }
        return "Short \(n)"
    }
}
