import Foundation

/// Makes word edges match the audio (design doc §5.3, EDIT-005: "never cut into speech").
///
/// whisper's word times are rough: it stretches words over pauses, so a 1-second pause can
/// disappear inside a word, and a cut at that word's edge can clip the next syllable. Two
/// fixes, in order:
/// 1. whisper's DTW timing gives a good *start* for each word (its onset).
/// 2. The audio level tells us where the real pauses are. A word ends where the quiet starts
///    (plus a small pad), the next starts where it ends (minus the pad). Between words with no
///    pause, the boundary goes on the quietest 10 ms near the onset.
public enum WordTiming {
    /// Room left around speech at a pause, so a cut there never clips a breath or a consonant.
    public static let pad = 0.05
    /// Quiet shorter than this is part of speech (stops in "t", "k", "p"), not a pause.
    public static let minimumPause = 0.2
    /// Sounds shorter than this inside a pause (a click, a gust of wind) don't break it up.
    static let minimumSound = 0.06

    /// Level (dBFS) above which a frame counts as speech: a bit above the recording's noise
    /// floor, scaled by how loud the speech is compared to that floor. When quiet and loud
    /// parts barely differ (all speech, or all noise), nothing counts as quiet.
    public static func speechThreshold(_ db: [Float]) -> Float { speechLevels(db).threshold }

    /// The speech threshold and the typical speech level (95th percentile).
    static func speechLevels(_ db: [Float]) -> (threshold: Float, speech: Float) {
        guard !db.isEmpty else { return (-.infinity, 0) }
        let sorted = db.sorted()
        let floor = sorted[sorted.count / 20]          // 5th percentile ≈ background noise
        let loud = sorted[sorted.count * 19 / 20]      // 95th percentile ≈ speech
        guard loud - floor >= 12 else { return (-.infinity, loud) }
        return (floor + max(6, 0.35 * (loud - floor)), loud)
    }

    /// The pauses in a recording, in source time. `start` is the source time of the first
    /// level frame (usually 0).
    public static func pauses(_ levels: AudioChunker.Levels, start: Double = 0) -> [TimeRange] {
        let db = levels.db
        let f = levels.frameSeconds
        guard !db.isEmpty, f > 0 else { return [] }
        let (threshold, speech) = speechLevels(db)

        // Runs of quiet frames.
        var quiet: [Range<Int>] = []
        var i = 0
        while i < db.count {
            if db[i] <= threshold {
                var j = i
                while j < db.count && db[j] <= threshold { j += 1 }
                quiet.append(i..<j)
                i = j
            } else {
                i += 1
            }
        }
        // Join quiet runs separated only by a very short sound.
        let blip = Int((minimumSound / f).rounded())
        var merged: [Range<Int>] = []
        for r in quiet {
            // …unless that sound is nearly as loud as speech: then it might be speech.
            if let last = merged.last, r.lowerBound - last.upperBound <= blip,
               db[last.upperBound..<r.lowerBound].allSatisfy({ $0 < speech - 8 }) {
                merged[merged.count - 1] = last.lowerBound..<r.upperBound
            } else {
                merged.append(r)
            }
        }
        let minFrames = Int((minimumPause / f).rounded())
        return merged.filter { $0.count >= minFrames }.map {
            TimeRange(start + Double($0.lowerBound) * f, start + Double($0.upperBound) * f)
        }
    }

    /// Adjusts word edges (source time, in order) to the pauses in the audio.
    public static func refine(_ words: inout [Word], levels: AudioChunker.Levels, start: Double = 0) {
        guard !words.isEmpty else { return }
        let pauses = pauses(levels, start: start)

        // 1. A word can't start in the middle of a pause: it starts where the sound comes back.
        for i in words.indices {
            let s = words[i].range.start
            if let p = pauses.first(where: { $0.contains(s) }), p.end - pad > s {
                words[i].range.start = p.end - pad
                words[i].range.end = max(words[i].range.end, words[i].range.start + 0.05)
            }
        }
        // Keep starts in order (two words moved to the end of the same pause).
        for i in words.indices.dropFirst() where words[i].range.start < words[i - 1].range.start + 0.02 {
            words[i].range.start = words[i - 1].range.start + 0.02
        }

        // 2. The edge between each word and the next.
        for i in words.indices {
            let s = words[i].range.start
            let nextStart = i + 1 < words.count ? words[i + 1].range.start : nil
            // Pauses after this word starts and before the next one starts.
            let between = pauses.filter { pause in
                pause.start > s + 0.02 && (nextStart.map { pause.start < $0 } ?? true)
            }
            if let first = between.first, nextStart != nil || first.start < words[i].range.end {
                words[i].range.end = max(s + 0.05, first.start + pad)
                if let next = nextStart, let last = between.last {
                    // The next word starts where the sound comes back after the pause, even if
                    // its onset says later: sound running straight into a word is part of it
                    // (DTW onsets can lag), so a cut in the pause never clips its start.
                    words[i + 1].range.start = max(words[i].range.end, min(next, last.end - pad))
                }
            } else if let next = nextStart {
                // No pause: words run into each other. Put the boundary where it's quietest.
                let limit = i + 2 < words.count ? words[i + 2].range.start - 0.05 : next + 0.05
                let lo = max(s + 0.05, next - 0.1), hi = min(next + 0.05, limit)
                let b = lo < hi ? quietest(levels, start: start, from: lo, to: hi) : next
                words[i].range.end = b
                words[i + 1].range.start = b
            }
            if words[i].range.end < words[i].range.start + 0.02 {
                words[i].range.end = words[i].range.start + 0.02
            }
        }
    }

    /// The time of the quietest 10 ms frame in a stretch.
    static func quietest(_ levels: AudioChunker.Levels, start: Double, from: Double, to: Double) -> Double {
        let f = levels.frameSeconds
        let a = max(0, Int(((from - start) / f).rounded(.up)))
        let b = min(levels.db.count - 1, Int(((to - start) / f).rounded(.down)))
        guard a <= b else { return from }
        var best = a
        for i in a...b where levels.db[i] < levels.db[best] { best = i }
        return start + Double(best) * f
    }
}
