import Foundation

/// "Even out scenes" (AUD-005): gives every scene a volume so they're all about as loud as
/// each other, e.g. when one take was recorded closer to the mic. Each scene is brought to the
/// middle one's loudness (the median, so one very quiet or loud scene doesn't pull the rest).
public enum SceneLevels {
    /// Most a scene is turned down or up (dB): beyond this it's probably not the same kind of
    /// sound (music, silence), so it's left alone-ish rather than blasted.
    public static let maxCut = -12.0
    public static let maxBoost = 6.0

    /// Loudness (LUFS) of the parts of a recording in `ranges` (recording seconds), from its
    /// 100 ms step energies (`LoudnessAnalyzer.allSteps`). nil if they're (nearly) silent.
    public static func loudness(steps: [Double], ranges: [TimeRange]) -> Double? {
        var picked: [Double] = []
        for r in ranges {
            let a = max(0, Int((r.start * 10).rounded())), b = min(steps.count, Int((r.end * 10).rounded()))
            if b > a { picked += steps[a..<b] }
        }
        return LoudnessAnalyzer.integrated(picked)
    }

    /// The volume for each scene (0…2), from its measured loudness: nil where it can't be
    /// measured (silent, too short) and stays as it is.
    public static func volumes(loudness: [Double?]) -> [Double?] {
        let known = loudness.compactMap { $0 }.sorted()
        guard known.count >= 2 else { return loudness.map { _ in nil } }
        let median = known.count % 2 == 1 ? known[known.count / 2] : (known[known.count / 2 - 1] + known[known.count / 2]) / 2
        return loudness.map { l in
            guard let l else { return nil }
            let db = min(maxBoost, max(maxCut, median - l))
            let v = pow(10, db / 20)
            // Whole percent, and 100% when it's within half a dB.
            return abs(db) < 0.5 ? 1 : min(Segment.maxVolume, (v * 100).rounded() / 100)
        }
    }
}
