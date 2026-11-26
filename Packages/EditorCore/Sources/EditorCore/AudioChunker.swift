import Foundation

/// Splits a recording's audio into chunks of about 25 seconds, cutting in the quietest moment
/// near each target length, so no word is cut in half. Each chunk is then recognised on its
/// own, which lets the language be detected per chunk (Czech and English mix in one video).
public enum AudioChunker {
    /// Loudness per frame, in dBFS (0 = full scale, -60 = very quiet). One value per `frameSeconds`.
    public struct Levels: Sendable {
        public var db: [Float]
        public var frameSeconds: Double
        public init(db: [Float], frameSeconds: Double) { self.db = db; self.frameSeconds = frameSeconds }
        public var duration: Double { Double(db.count) * frameSeconds }
    }

    public static let minChunk = 18.0
    public static let maxChunk = 28.0
    /// Chunks that never get louder than this have no speech and are skipped (whisper
    /// tends to invent words for silence).
    public static let silenceDB: Float = -45

    /// Chunk ranges (in seconds from the start of the audio), skipping silent ones.
    public static func chunks(_ levels: Levels) -> [TimeRange] {
        let n = levels.db.count
        guard n > 0 else { return [] }
        let f = levels.frameSeconds
        // Smooth over ~0.3 s so a single quiet frame inside a word doesn't count as a pause.
        let window = max(1, Int((0.3 / f).rounded()))
        var cuts: [Int] = [0]
        var start = 0
        while Double(n - start) * f > maxChunk {
            let lo = start + Int(minChunk / f), hi = min(n - 1, start + Int(maxChunk / f))
            var best = hi, bestLevel = Float.infinity
            var i = lo
            while i <= hi {
                let a = max(0, i - window / 2), b = min(n, i + window / 2 + 1)
                var sum: Float = 0
                for j in a..<b { sum += levels.db[j] }
                let avg = sum / Float(b - a)
                if avg < bestLevel { bestLevel = avg; best = i }
                i += 1
            }
            cuts.append(best)
            start = best
        }
        cuts.append(n)
        var ranges: [TimeRange] = []
        for k in 0..<(cuts.count - 1) {
            let a = cuts[k], b = cuts[k + 1]
            guard b > a, levels.db[a..<b].max() ?? -100 > silenceDB else { continue }
            ranges.append(TimeRange(Double(a) * f, Double(b) * f))
        }
        return ranges
    }
}
