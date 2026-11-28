import Foundation

/// Where the speaker's face is across a recording (SHORT-004), so a vertical Short's crop can
/// follow it. Found once per recording in the background (Vision face detection a few times a
/// second) and cached; this type holds the result and makes it calm enough to follow.
///
/// A real camera operator doesn't chase every nod: the path ignores small movements, moves
/// smoothly to a new place when the face really moves, and holds still when no face is seen.
public struct FaceTrack: Codable, Sendable, Hashable {
    /// Bumped when detection or smoothing changes, so old caches are redone.
    public static let currentVersion = 1
    public var version = FaceTrack.currentVersion
    /// Seconds between samples (sample i is at i × interval in the recording).
    public var interval: Double
    /// The face's centre across the picture (0 = left edge, 1 = right edge), smoothed.
    public var xs: [Double]

    public init(interval: Double, xs: [Double]) { self.interval = interval; self.xs = xs }

    /// The face position at recording time `t` (between samples it slides in a straight line).
    public func x(at t: Double) -> Double {
        guard !xs.isEmpty, interval > 0 else { return 0.5 }
        let f = max(0, t / interval)
        let i = min(Int(f), xs.count - 1)
        guard i + 1 < xs.count else { return xs[i] }
        let p = f - Double(i)
        return xs[i] + (xs[i + 1] - xs[i]) * p
    }

    /// Movements smaller than this (a fraction of the picture width) are ignored.
    static let deadZone = 0.05

    /// The followable path from raw detections (nil where no face was found).
    public static func smoothed(_ raw: [Double?], interval: Double) -> FaceTrack {
        guard let first = raw.compactMap({ $0 }).first else {
            return FaceTrack(interval: interval, xs: Array(repeating: 0.5, count: raw.count))
        }
        // 1. Gaps hold the last face seen (the start takes the first one).
        var filled: [Double] = []
        var last = first
        for x in raw { if let x { last = x }; filled.append(last) }
        // 2. A median over 5 samples drops single wrong detections.
        let median = filled.indices.map { i -> Double in
            let window = filled[max(0, i - 2)...min(filled.count - 1, i + 2)].sorted()
            return window[window.count / 2]
        }
        // 3. Follow like a camera operator: stay put for small movements; for bigger ones,
        //    move a quarter of the remaining way each sample.
        var follow: [Double] = []
        var position = median[0]
        var target = median[0]
        for x in median {
            if abs(x - target) > deadZone { target = x }
            position += (target - position) * 0.25
            follow.append(position)
        }
        // 4. A moving average over about a second rounds off the starts and stops.
        let half = max(1, Int((0.5 / interval).rounded()))
        let xs = follow.indices.map { i -> Double in
            let window = follow[max(0, i - half)...min(follow.count - 1, i + half)]
            return window.reduce(0, +) / Double(window.count)
        }
        return FaceTrack(interval: interval, xs: xs)
    }
}
