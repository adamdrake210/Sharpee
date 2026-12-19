import Foundation

/// "Lift quiet voices" (AUD-003): brings quiet speech up to the main voice, word by word. Made
/// for a conversation recorded on one microphone where the other voice is much quieter, like
/// ChatGPT on a phone speaker next to the RØDE (measured: the speaker about -20 dB, the phone about
/// -42 dB). A compressor can't close a gap that big without squashing the main voice, but the
/// transcript says exactly where each word is, so each word can be measured and lifted on its own.
///
/// The plan only ever turns words *up*, and only words well below the main voice; the pauses
/// between sentences are left as they are, so the room isn't lifted there. Inside a quiet
/// stretch the lift carries across the short gaps between words, so it doesn't pump.
/// The app applies the plan to the recording's sound before the other effects
/// (`VoiceProcessor`), and the Peak Limiter at the end catches any lifted peak.
public enum Leveller {
    /// A point on the gain curve: at `time` (seconds in the recording) multiply by `gain`
    /// (1 = unchanged). Between points the gain goes in a straight line; before the first and
    /// after the last it's 1.
    public struct Point: Equatable, Sendable {
        public var time: Double
        public var gain: Double
        public init(time: Double, gain: Double) { self.time = time; self.gain = gain }
    }

    /// Loudness readings are one per this many seconds (RMS of the samples in it).
    public static let frame = 0.01
    /// The most a word is lifted, in dB (about 16×).
    public static let maxLift = 24.0
    /// Words up to this many dB below the main voice are its normal ups and downs: left alone.
    public static let normalRange = 6.0
    /// Quieter than this (dB) isn't speech worth lifting (a breath, the room).
    public static let quietest = -62.0
    /// Words closer than this (seconds) count as one stretch of speech: the lift carries across.
    public static let joinGap = 0.6
    /// The lift starts this long before a word and ends this long after it (transcribed word
    /// times can be a little late or early), less if the next word is nearer.
    public static let pad = 0.12
    /// How long the lift takes to come in and go out (seconds).
    public static let ramp = 0.05

    /// The gain curve for a recording: `words` are its transcript's word times (in order),
    /// `rms` its loudness readings (one per `frame`, linear 0…1).
    public static func plan(words: [TimeRange], rms: [Float]) -> [Point] {
        let raw = wordLevels(words, rms: rms)
        let levels = smoothed(raw, words: words)
        guard let main = mainLevel(levels, words: words) else { return [] }
        let gains = words.indices.map { i -> Double in
            guard let near = levels[i], near > quietest else { return 1 }
            // Whether to lift: the word must be quiet both itself and with its neighbours, so a
            // soft word among loud ones isn't lifted, and neither is a loud word among quiet
            // ones (the speaker saying "Wow" over ChatGPT).
            if main - max(raw[i] ?? near, near) <= normalRange { return 1 }
            // How much: from the neighbourhood, so a quiet stretch is lifted evenly.
            return pow(10, min(main - near, maxLift) / 20)
        }
        return points(words: words, gains: gains)
    }

    /// Each word's loudness in dB: the 80th percentile of its readings (the voiced part of the
    /// word, not the gaps between syllables). nil for a word too short to measure.
    static func wordLevels(_ words: [TimeRange], rms: [Float]) -> [Double?] {
        words.map { w in
            let a = max(0, Int(w.start / frame)), b = min(rms.count, Int((w.end / frame).rounded(.up)))
            guard b - a >= 2 else { return nil }
            let sorted = rms[a..<b].sorted()
            let value = Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.8))])
            return 20 * log10(max(value, 1e-7))
        }
    }

    /// Each word's level replaced by the median of it and up to two words either side in the
    /// same stretch of speech, so one soft word (a trailing "um") isn't lifted on its own and
    /// a change of speaker still shows within a couple of words.
    static func smoothed(_ levels: [Double?], words: [TimeRange]) -> [Double?] {
        levels.indices.map { i in
            var near: [Double] = []
            for j in max(0, i - 2)...min(levels.count - 1, i + 2) {
                guard let l = levels[j] else { continue }
                // Only words in the same stretch (no long pause in between).
                let (a, b) = (min(i, j), max(i, j))
                if (a..<b).contains(where: { words[$0 + 1].start - words[$0].end > joinGap }) { continue }
                near.append(l)
            }
            guard !near.isEmpty else { return nil }
            near.sort()
            return near[near.count / 2]
        }
    }

    /// The main voice's level: the loudness that 70% of the speech (by time) is quieter than.
    /// The main speaker usually talks most and loudest, so this lands on their voice even when
    /// a third of the words are the quiet one's.
    static func mainLevel(_ levels: [Double?], words: [TimeRange]) -> Double? {
        let measured = zip(levels, words).compactMap { l, w in l.flatMap { $0 > quietest ? ($0, w.duration) : nil } }
        guard !measured.isEmpty else { return nil }
        let sorted = measured.sorted { $0.0 < $1.0 }
        let total = sorted.reduce(0) { $0 + $1.1 }
        var sum = 0.0
        for (level, duration) in sorted {
            sum += duration
            if sum >= total * 0.7 { return level }
        }
        return sorted.last?.0
    }

    /// The curve: each run of lifted words (joined by short gaps) gets its gains, with a short
    /// ramp in before and out after; everything else stays at 1.
    static func points(words: [TimeRange], gains: [Double]) -> [Point] {
        var out: [Point] = []
        func add(_ time: Double, _ gain: Double) {
            out.append(Point(time: max(time, out.last?.time ?? -.infinity), gain: gain))   // never back in time
        }
        func padBefore(_ i: Int) -> Double { i == 0 ? pad : min(pad, (words[i].start - words[i - 1].end) / 2) }
        func padAfter(_ i: Int) -> Double { i == words.count - 1 ? pad : min(pad, (words[i + 1].start - words[i].end) / 2) }
        var i = 0
        while i < words.count {
            guard gains[i] > 1 else { i += 1; continue }
            let start = words[i].start - max(0, padBefore(i))
            add(start - ramp, 1)
            add(start, gains[i])
            var j = i
            while true {
                add(words[j].end, gains[j])
                guard j + 1 < words.count, gains[j + 1] > 1, words[j + 1].start - words[j].end <= joinGap else { break }
                j += 1
                add(words[j].start, gains[j])
            }
            let end = words[j].end + max(0, padAfter(j))
            add(end, gains[j])
            add(end + ramp, 1)
            i = j + 1
        }
        return out
    }

    /// The gain at a time on the curve.
    public static func gain(at time: Double, in points: [Point]) -> Double {
        guard let first = points.first, let last = points.last, time > first.time, time < last.time else { return 1 }
        // Binary search for the first point after `time`.
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        let a = points[lo - 1], b = points[lo]
        guard b.time > a.time else { return b.gain }
        return a.gain + (b.gain - a.gain) * (time - a.time) / (b.time - a.time)
    }
}
