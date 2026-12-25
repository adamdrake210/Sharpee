import AVFoundation
import EditorCore

/// Measures how loud the edited video's final mix is (AUD-006): reads only its sound, mixed
/// exactly as it plays and exports (volumes, fades, ducking, Voice Clean-up), so it's quick:
/// no pictures are decoded.
nonisolated enum LoudnessCheck {
    /// The format both the measurement and the normalised export use.
    static var settings: [String: Any] { [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ] }

    /// Reads the whole mix of `composition` through `audioMix`. `progress` gets 0…1.
    @concurrent
    static func measure(_ composition: AVComposition, audioMix: AVAudioMix?,
                        progress: (@Sendable (Double) -> Void)? = nil) async throws -> LoudnessAnalyzer {
        var analyzer = LoudnessAnalyzer(channels: 2)
        let tracks = try await composition.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return analyzer }
        let duration = try await composition.load(.duration).seconds
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = audioMix
        output.audioTimePitchAlgorithm = .spectral      // as the player and the export (speed changes)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CancellationError() }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            withSamples(sample) { pointer, frames in analyzer.add(pointer, frames: frames) }
            if let progress, duration > 0 {
                progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration))
            }
        }
        if reader.status == .failed { throw reader.error ?? CancellationError() }
        return analyzer
    }

    /// Measures a whole file's sound (a recording or its Voice Clean-up copy), mixed to mono so
    /// mono and stereo recordings compare fairly. For "Even out scenes" (AUD-005).
    @concurrent
    static func measureFile(_ url: URL) async throws -> LoudnessAnalyzer {
        var analyzer = LoudnessAnalyzer(channels: 1)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return analyzer }
        let reader = try AVAssetReader(asset: asset)
        var mono = settings
        mono[AVNumberOfChannelsKey] = 1
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: mono)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CancellationError() }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            withSamples(sample, channels: 1) { pointer, frames in analyzer.add(pointer, frames: frames) }
        }
        if reader.status == .failed { throw reader.error ?? CancellationError() }
        return analyzer
    }

    /// Calls `body` with the interleaved float samples of an audio sample buffer (in place, so
    /// changes go into the buffer). Skipped if its memory isn't in one piece.
    static func withSamples(_ sample: CMSampleBuffer, channels: Int = 2, _ body: (UnsafeMutablePointer<Float>, Int) -> Void) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0, total = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length,
                                          totalLengthOut: &total, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length == total else { return }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames * channels * MemoryLayout<Float>.size <= total else { return }
        pointer.withMemoryRebound(to: Float.self, capacity: frames * channels) { body($0, frames) }
    }
}

/// A composition built only to be measured, handed to the background in one piece. AVFoundation
/// objects aren't marked Sendable, but this one isn't touched by anything else afterwards.
nonisolated struct BuiltMix: @unchecked Sendable {
    let composition: AVComposition
    let audioMix: AVAudioMix?

    @concurrent
    func measure() async throws -> LoudnessAnalyzer {
        try await LoudnessCheck.measure(composition, audioMix: audioMix)
    }
}
