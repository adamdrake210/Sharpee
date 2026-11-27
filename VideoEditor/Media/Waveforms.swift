import Foundation
import EditorCore

/// A recording's loudness, for drawing its waveform on the timeline.
///
/// One value per 10 ms (dBFS), the same measurement the transcriber uses. Levels are shown
/// on a dB scale between the recording's noise floor and its loudest moments, so quiet
/// pauses look flat and speech looks full, whatever the recording volume.
nonisolated struct Waveform: Sendable {
    let db: [Float]
    let frameSeconds: Double
    /// dB shown as an empty bar / a full bar.
    let low: Float
    let high: Float

    init(levels: AudioChunker.Levels) {
        db = levels.db
        frameSeconds = levels.frameSeconds
        let sorted = levels.db.sorted()
        let floor = sorted.isEmpty ? -60 : sorted[sorted.count / 20]                   // ≈ noise floor
        high = sorted.isEmpty ? 0 : max(floor + 10, sorted[sorted.count * 995 / 1000])  // ≈ loudest speech
        // Start the scale a bit above the noise floor, so background noise in pauses draws
        // as a flat line and pauses stand out.
        low = floor + 0.3 * (high - floor)
    }

    /// 0…1: the loudest moment between two source times.
    func level(from t0: Double, to t1: Double) -> Double {
        guard !db.isEmpty else { return 0 }
        let a = max(0, min(db.count - 1, Int(t0 / frameSeconds)))
        let b = max(a + 1, min(db.count, Int((t1 / frameSeconds).rounded(.up))))
        var peak = -Float.infinity
        for i in a..<b where db[i] > peak { peak = db[i] }
        return Double(max(0, min(1, (peak - low) / (high - low))))
    }
}

/// Loads waveforms from the project's cache, or measures them from the audio and caches them
/// (`<project>/cache/waveforms/<recording>.f32`: raw 32-bit floats, one per 10 ms).
nonisolated enum WaveformStore {
    static func cacheURL(package: URL, source: SourceID) -> URL {
        package.appending(path: "cache/waveforms/\(source).f32")
    }

    @concurrent
    static func load(mediaURL: URL, cacheURL: URL) async -> Waveform? {
        let frame = 0.01
        if let data = try? Data(contentsOf: cacheURL), !data.isEmpty {
            let db = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return Waveform(levels: .init(db: db, frameSeconds: frame))
        }
        guard let audio = try? await Transcriber.readAudio(mediaURL) else { return nil }
        let levels = Transcriber.levels(audio.samples)
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let data = levels.db.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: cacheURL)
        return Waveform(levels: levels)
    }
}
