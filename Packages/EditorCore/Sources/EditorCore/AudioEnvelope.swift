import Foundation

/// How loud a sound or music item on a layer is at each moment: its fades in and out, and
/// "lower under speech" (ducking), which turns music down while someone speaks in the scenes
/// and back up in the pauses. Used by the preview, the export and the timeline's waveform,
/// so they all agree.
///
/// The level here is a factor 0…1 on top of the item's own volume.
public enum AudioEnvelope {
    /// Ducking starts this long before speech and reaches the lower level as it starts…
    public static let duckAttack = 0.25
    /// …and comes back up over this long after speech stops.
    public static let duckRelease = 0.5
    /// Pauses shorter than this stay ducked, so the music doesn't pump up and down between words.
    public static let duckBridge = 1.0
    /// The level "Lower under speech" uses when switched on.
    public static let defaultDuck = 0.3
    /// Longest fade the inspector offers.
    public static let maxFade = 10.0

    /// When someone is speaking on the timeline: the kept words of scenes that can be heard,
    /// with short pauses between them joined up. Sorted.
    public static func speech(_ resolved: ResolvedVideo) -> [TimeRange] {
        var words: [TimeRange] = []
        for id in resolved.keptWords {
            guard let w = resolved.wordTimes[id], w.duration > 0 else { continue }
            // A muted scene isn't speech you hear, so the music needn't make room for it.
            if let seg = resolved.segment(at: (w.start + w.end) / 2), (seg.segment.volume ?? 1) <= 0.001 { continue }
            words.append(w)
        }
        words.sort { $0.start < $1.start }
        var merged: [TimeRange] = []
        for w in words {
            if let last = merged.last, w.start - last.end < duckBridge {
                merged[merged.count - 1] = TimeRange(last.start, max(last.end, w.end))
            } else {
                merged.append(w)
            }
        }
        return merged
    }

    /// The fade lengths actually used: each at most half the item, so they never overlap.
    public static func fades(_ item: Item, length: Double) -> (in: Double, out: Double) {
        let half = max(0, length / 2)
        return (min(max(0, item.fadeIn ?? 0), half), min(max(0, item.fadeOut ?? 0), half))
    }

    /// The level factor (0…1) at timeline time `t` for an item playing over `span`.
    public static func gain(at t: Double, span: TimeRange, item: Item, speech: [TimeRange]) -> Double {
        guard span.contains(t) || t == span.end else { return 1 }
        var g = 1.0
        let (fi, fo) = fades(item, length: span.duration)
        if fi > 0 { g = min(g, (t - span.start) / fi) }
        if fo > 0 { g = min(g, (span.end - t) / fo) }
        if let low = item.duck { g *= duckFactor(at: t, low: low, speech: speech) }
        return max(0, min(1, g))
    }

    /// 1 away from speech, `low` during it, sliding between the two around it.
    static func duckFactor(at t: Double, low: Double, speech: [TimeRange]) -> Double {
        var depth = 0.0          // 0 = not ducked … 1 = fully ducked
        for r in speech {
            if r.start - duckAttack > t { break }
            if t >= r.start && t <= r.end { depth = 1; break }
            if t < r.start { depth = max(depth, 1 - (r.start - t) / duckAttack) }
            else if t - r.end < duckRelease { depth = max(depth, 1 - (t - r.end) / duckRelease) }
        }
        return 1 - depth * (1 - max(0, min(1, low)))
    }

    /// The level at every moment it changes direction, in time order, covering the whole item:
    /// sliding in a straight line from one point to the next gives the level in between.
    public static func points(span: TimeRange, item: Item, speech: [TimeRange]) -> [(time: Double, gain: Double)] {
        var times: [Double] = [span.start, span.end]
        let (fi, fo) = fades(item, length: span.duration)
        if fi > 0 { times.append(span.start + fi) }
        if fo > 0 { times.append(span.end - fo) }
        if item.duck != nil {
            for r in speech where r.end + duckRelease > span.start && r.start - duckAttack < span.end {
                times += [r.start - duckAttack, r.start, r.end, r.end + duckRelease]
            }
        }
        let inside = Set(times.filter { $0 >= span.start && $0 <= span.end }.map { ($0 * 1_000_000).rounded() / 1_000_000 })
        return inside.sorted().map { ($0, gain(at: $0, span: span, item: item, speech: speech)) }
    }

    /// Whether an item's level changes over time at all (fades or ducking set).
    public static func varies(_ item: Item) -> Bool {
        (item.fadeIn ?? 0) > 0 || (item.fadeOut ?? 0) > 0 || item.duck != nil
    }
}
