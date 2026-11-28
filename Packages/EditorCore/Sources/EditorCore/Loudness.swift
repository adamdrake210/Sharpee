import Foundation

/// Loudness as YouTube measures it (AUD-006): "integrated loudness" in LUFS, per ITU-R BS.1770
/// / EBU R128. YouTube turns videos louder than about −14 LUFS down, so a video mixed to −14 is
/// as loud as it can be without being turned down, and not quieter than other videos.
///
/// Feed it the final mix (48 kHz, interleaved float samples); it also keeps the peak of every
/// 10 ms, which `normalizer` uses to keep peaks under a ceiling after turning the mix up.
public struct LoudnessAnalyzer: Sendable {
    public let channels: Int
    public static let sampleRate = 48_000
    /// Samples per 100 ms (loudness is measured in 400 ms blocks, every 100 ms).
    static let stepFrames = 4_800
    /// Samples per 10 ms (peak resolution for the limiter).
    public static let peakFrames = 480

    // K-weighting (BS.1770 at 48 kHz): a high shelf (+4 dB above ~2 kHz, like a head) then a
    // high-pass (ignores rumble). Two filters per channel, state carried between calls.
    private struct Biquad: Sendable {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }
    private var shelf: [Biquad]
    private var highPass: [Biquad]

    /// Sum of K-weighted squares per 100 ms step (all channels added).
    private var steps: [Double] = []
    private var stepSum = 0.0
    private var stepCount = 0
    /// Largest absolute sample per 10 ms.
    public private(set) var peaks: [Float] = []
    private var peak: Float = 0
    private var peakCount = 0
    public private(set) var frames = 0

    public init(channels: Int = 2) {
        self.channels = channels
        let s = Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
                       a1: -1.69065929318241, a2: 0.73248077421585)
        let h = Biquad(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621)
        shelf = Array(repeating: s, count: channels)
        highPass = Array(repeating: h, count: channels)
    }

    /// Adds `count` frames of interleaved samples.
    public mutating func add(_ samples: UnsafePointer<Float>, frames count: Int) {
        for f in 0..<count {
            var framePeak: Float = 0
            for c in 0..<channels {
                let x = samples[f * channels + c]
                framePeak = max(framePeak, abs(x))
                let k = highPass[c].run(shelf[c].run(Double(x)))
                stepSum += k * k
            }
            peak = max(peak, framePeak)
            peakCount += 1
            if peakCount == Self.peakFrames { peaks.append(peak); peak = 0; peakCount = 0 }
            stepCount += 1
            if stepCount == Self.stepFrames { steps.append(stepSum); stepSum = 0; stepCount = 0 }
        }
        frames += count
    }

    /// Convenience for tests and small buffers.
    public mutating func add(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { add($0.baseAddress!, frames: samples.count / channels) }
    }

    /// Integrated loudness in LUFS, or nil if it's (nearly) silent. Gated as BS.1770: 400 ms
    /// blocks quieter than −70 LUFS don't count, then blocks 10 LU below the average of the
    /// rest don't count (pauses don't drag the number down).
    public var integrated: Double? { Self.integrated(allSteps) }

    /// K-weighted energy of every 100 ms (step i covers i·0.1 s to (i+1)·0.1 s of what was fed).
    public var allSteps: [Double] {
        stepCount > 0 ? steps + [stepSum] : steps      // (the last, partial step)
    }

    /// Integrated loudness of some 100 ms steps (see `allSteps`), gated as above.
    public static func integrated(_ all: [Double]) -> Double? {
        guard all.count >= 4 else { return nil }
        let blockFrames = Double(4 * Self.stepFrames)
        let blocks = (0...(all.count - 4)).map { i in (all[i] + all[i+1] + all[i+2] + all[i+3]) / blockFrames }
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
        let loud = blocks.filter { $0 > 0 && lufs($0) > -70 }
        guard !loud.isEmpty else { return nil }
        let relative = lufs(loud.reduce(0, +) / Double(loud.count)) - 10
        let kept = loud.filter { lufs($0) > relative }
        guard !kept.isEmpty else { return nil }
        return lufs(kept.reduce(0, +) / Double(kept.count))
    }

    /// The loudest sample, in dBFS.
    public var peakDB: Double {
        let p = max(peaks.max() ?? 0, peak)
        return p > 0 ? 20 * log10(Double(p)) : -.infinity
    }

    /// The gain that brings the mix to `target` LUFS, keeping every sample under `ceiling` dBFS
    /// (nil if there's nothing to measure). Turning up by more than 20 dB isn't done: that's
    /// a mostly silent video, not a quiet one.
    public func normalizer(target: Double, ceiling: Double) -> LoudnessNormalizer? {
        let all = allSteps
        guard let measured = Self.integrated(all) else { return nil }
        var allPeaks = peaks
        if peakCount > 0 { allPeaks.append(peak) }
        // The limiter turns loud moments down, which makes the whole a little quieter than
        // planned; predict the result from the measured blocks and correct the gain (a few
        // rounds are enough).
        var gainDB = min(20, target - measured)
        var result: LoudnessNormalizer!
        for _ in 0..<4 {
            result = LoudnessNormalizer(gain: Float(pow(10, gainDB / 20)), ceiling: Float(pow(10, ceiling / 20)),
                                        peaks: allPeaks, measured: measured, gainDB: gainDB)
            let perStep = Self.stepFrames / Self.peakFrames
            let scaled = all.enumerated().map { i, energy in energy * result.meanSquareGain(blocks: (i * perStep)..<((i + 1) * perStep)) }
            guard let predicted = Self.integrated(scaled) else { break }
            let miss = target - predicted
            if abs(miss) < 0.05 { break }
            gainDB = min(26, gainDB + miss)      // (up to 20 dB, plus what the limiter takes)
        }
        return result
    }
}

/// Applies a loudness gain to the mix (second pass of the export), with a limiter that turns
/// down only the moments that would go over the ceiling. Because every 10 ms peak is known in
/// advance, the gain is already down when a loud moment arrives, without delaying the sound.
public struct LoudnessNormalizer: Sendable {
    public let measured: Double
    public let gainDB: Double
    /// Gain at each 10 ms boundary; the gain slides in a straight line between them.
    let boundaries: [Float]

    /// How fast the gain may come back up after a loud moment: 0.6 dB per 10 ms (6 dB per
    /// 100 ms). Faster, and the level audibly pumps.
    static let risePerBlock: Float = pow(10, 0.6 / 20)

    init(gain: Float, ceiling: Float, peaks: [Float], measured: Double, gainDB: Double) {
        self.measured = measured; self.gainDB = gainDB
        // What each 10 ms needs so its peak stays under the ceiling.
        let need = peaks.map { p in p * gain > ceiling ? ceiling / p : gain }
        // Boundary k lies between block k-1 and block k: under both, so the straight slide
        // across a block never goes above what the block needs.
        var b = [Float](repeating: gain, count: need.count + 1)
        for k in 0...need.count {
            let before = k > 0 ? need[k - 1] : gain
            let after = k < need.count ? need[k] : gain
            b[k] = min(before, after)
        }
        // Come back up gently (never faster than risePerBlock).
        for k in 1..<b.count { b[k] = min(b[k], b[k - 1] * Self.risePerBlock) }
        boundaries = b
    }

    /// The average squared gain over some 10 ms blocks (how much it scales their energy).
    func meanSquareGain(blocks: Range<Int>) -> Double {
        var sum = 0.0, n = 0
        for k in blocks where k + 1 < boundaries.count {
            let a = Double(boundaries[k]), b = Double(boundaries[k + 1])
            sum += (a * a + a * b + b * b) / 3        // mean of a straight slide, squared
            n += 1
        }
        return n == 0 ? Double(boundaries.last ?? 1) * Double(boundaries.last ?? 1) : sum / Double(n)
    }

    /// Gain at a frame of the mix.
    public func gain(atFrame frame: Int) -> Float {
        let block = frame / LoudnessAnalyzer.peakFrames
        guard block + 1 < boundaries.count else { return boundaries.last ?? 1 }
        let t = Float(frame % LoudnessAnalyzer.peakFrames) / Float(LoudnessAnalyzer.peakFrames)
        return boundaries[block] + (boundaries[block + 1] - boundaries[block]) * t
    }

    /// Applies the gain to interleaved samples starting at `firstFrame` of the mix.
    public func apply(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int, firstFrame: Int) {
        for f in 0..<frames {
            let g = gain(atFrame: firstFrame + f)
            for c in 0..<channels { samples[f * channels + c] *= g }
        }
    }
}
