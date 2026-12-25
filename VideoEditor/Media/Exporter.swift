import AVFoundation
import EditorCore

/// Export settings (EXP-001): 1080p canvas, the first recording's frame rate.
nonisolated enum ExportCodec: String, CaseIterable, Sendable {
    case h264, hevc
    var avCodec: AVVideoCodecType { self == .h264 ? .h264 : .hevc }
    var label: String { self == .h264 ? "H.264 (plays everywhere)" : "HEVC (smaller files)" }
}

/// Writes the edited video to a movie file (design doc §6, spike step 7).
///
/// The same composition and the same `VideoCompositor` as playback, so the export looks
/// exactly like the preview, but always from the original files.
/// `AVAssetReaderVideoCompositionOutput` asks the compositor for every frame, as AVPlayer
/// does; the frames go straight into `AVAssetWriter` (hardware H.264/HEVC encoder). Audio is
/// read as PCM (already cut by the composition) and encoded to AAC.
///
/// Spike result: ~8× real time for 1080p without background blur (M5).
nonisolated struct Exporter {
    let resolved: ResolvedVideo
    /// The files to read, per recording.
    let files: [SourceID: URL]
    let codec: ExportCodec
    let destination: URL
    /// Captions to draw into the picture.
    var captions: CaptionOverlays? = nil
    /// Cleaned-up sound to use instead of a recording's own (Voice Clean-up, compressor).
    var voices: [SourceID: URL] = [:]
    /// Face paths for a Short that follows the speaker (SHORT-004).
    var faces: [SourceID: FaceTrack] = [:]
    /// Background blur's prepared outlines (recordings without them are done live).
    var masks: [SourceID: MaskStore] = [:]
    /// Screen recordings (a window's odd shape is shown whole).
    var screens: Set<SourceID> = []
    /// "Fix sync": how late each recording's picture is (`SourceMedia.pictureDelay`).
    var pictureDelays: [SourceID: Double] = [:]
    /// "Make YouTube-ready" (AUD-006): the loudness to bring the mix to, in LUFS (nil = as is).
    var loudnessTarget: Double? = nil
    /// Only this stretch of the video (timeline seconds), e.g. a clip saved to the library
    /// (LIB-004); nil = all of it. The file starts at 0 either way.
    var timeRange: TimeRange? = nil
    /// Peaks are kept under this (dBFS); a little below YouTube's −1 dBTP, as AAC encoding can
    /// push peaks up slightly.
    static let peakCeiling = -1.5

    enum Failure: LocalizedError {
        case nothingToExport, failed(String)
        var errorDescription: String? {
            switch self {
            case .nothingToExport: "There's nothing to export: the video is empty."
            case .failed(let detail): "Export failed: \(detail)"
            }
        }
    }

    /// ~18 Mbps at 30 fps (YouTube recommends 8–12 for 1080p30; a bit more keeps it clean
    /// after YouTube re-encodes), scaled with the frame rate.
    static func bitRate(fps: Double) -> Int { Int(18_000_000 * max(1, fps / 30)) }

    /// Runs the export. `progress` gets 0…1 (on a background thread). Cancelling the task
    /// stops it and deletes the partial file.
    @concurrent
    func run(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard resolved.duration > 0 else { throw Failure.nothingToExport }
        let range = timeRange.map { TimeRange(max(0, $0.start), min(resolved.duration, $0.end)) } ?? TimeRange(0, resolved.duration)
        guard range.duration > 0 else { throw Failure.nothingToExport }
        await Silence.prepare()
        var sources: [SourceID: LoadedSource] = [:]
        for (id, url) in files { sources[id] = try await LoadedSource.load(url); sources[id]?.isScreen = screens.contains(id)
            sources[id]?.pictureDelay = pictureDelays[id] ?? 0 }
        // Kept for the whole export (see `VoiceProcessor.load`).
        var voiceFiles: [SourceID: LoadedSource] = [:]
        for (id, url) in voices { voiceFiles[id] = await VoiceProcessor.load(url) }
        let voiceTracks = voiceFiles.compactMapValues(\.audio)
        defer { _ = voiceFiles }
        let (composition, videoComposition, audioMix) = try CompositionBuilder.build(resolved, sources: sources, voices: voiceTracks,
                                                                             captions: captions?.isEmpty == false ? captions : nil,
                                                                             faces: faces, masks: masks)
        try? FileManager.default.removeItem(at: destination)

        // Loudness: first read just the sound (quick) to measure it, then turn the whole mix up
        // or down to the target while exporting, keeping peaks under the ceiling.
        var normalizer: LoudnessNormalizer?
        if let loudnessTarget {
            let analyzer = try await LoudnessCheck.measure(composition, audioMix: audioMix) { p in progress(p * 0.05) }
            normalizer = analyzer.normalizer(target: loudnessTarget, ceiling: Self.peakCeiling)
        }
        let share = normalizer == nil && loudnessTarget == nil ? 0.0 : 0.05

        // Reader: video through our compositor, audio mixed down to PCM.
        let reader = try AVAssetReader(asset: composition)
        let start = CMTime(seconds: range.start, preferredTimescale: 600)
        if timeRange != nil {
            reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: range.duration, preferredTimescale: 600))
        }
        let videoTracks = try await composition.loadTracks(withMediaType: .video)
        let audioTracks = try await composition.loadTracks(withMediaType: .audio)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            // The format our compositor renders into, so nothing is converted before the encoder.
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        videoOut.videoComposition = videoComposition
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)
        var audioOut: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            // Float samples when they're adjusted for loudness; 16-bit otherwise.
            let a = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: normalizer != nil ? LoudnessCheck.settings : [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            a.audioMix = audioMix                 // scene volumes
            a.audioTimePitchAlgorithm = .spectral // sped-up or slowed stretches keep the voice's pitch
            // Samples we change must be our own copies.
            a.alwaysCopiesSampleData = normalizer != nil
            reader.add(a)
            audioOut = a
        }

        // Writer: Rec.709 tags, so players don't have to guess the colours (spike gotcha 2).
        let fileType: AVFileType = destination.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        let fps = 1 / videoComposition.frameDuration.seconds
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: Int(videoComposition.renderSize.width),
            AVVideoHeightKey: Int(videoComposition.renderSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitRate(fps: fps),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: Int(fps.rounded()) * 2,   // a keyframe every 2 s
            ] as [String: Any],
        ])
        videoIn.expectsMediaDataInRealTime = false     // offline: the encoder can take its time
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            audioIn = a
        }

        guard reader.startReading() else { throw reader.error ?? Failure.failed("couldn't read the recordings") }
        guard writer.startWriting() else { throw writer.error ?? Failure.failed("couldn't write the file") }
        // The session starts at the stretch's first frame, so the file starts at 0.
        writer.startSession(atSourceTime: start)

        // Video and audio are pulled in parallel, each on its own queue; the writer interleaves.
        let videoPipe = ExportPipe(output: videoOut, input: videoIn, label: "export.video") { t in
            progress(share + (1 - share) * min(1, max(0, t - range.start) / range.duration))
        }
        let audioPipe = audioOut.flatMap { o in audioIn.map { ExportPipe(output: o, input: $0, label: "export.audio") } }
        if let normalizer {
            audioPipe?.process = { sample in
                let first = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * 48_000).rounded())
                LoudnessCheck.withSamples(sample) { pointer, frames in
                    normalizer.apply(pointer, frames: frames, channels: 2, firstFrame: first)
                }
            }
        }
        await withTaskCancellationHandler {
            async let v: Void = videoPipe.run()
            async let a: Void = audioPipe?.run() ?? ()
            _ = await (v, a)
        } onCancel: {
            videoPipe.stop()
            audioPipe?.stop()
        }

        if Task.isCancelled || videoPipe.stopped {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw reader.error ?? Failure.failed("reading stopped")
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Failure.failed("writing didn't finish") }
        progress(1)
    }
}

/// Moves samples from a reader output to a writer input on its own queue.
/// Reader and writer objects aren't Sendable; this box carries them into the
/// `requestMediaDataWhenReady` callback, which always runs on `queue`.
private nonisolated final class ExportPipe: @unchecked Sendable {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    let queue: DispatchQueue
    let onTime: (@Sendable (Double) -> Void)?
    /// Changes each sample buffer before it's written (the loudness gain). Set before `run`.
    var process: ((CMSampleBuffer) -> Void)?
    private let lock = NSLock()
    private var _stopped = false
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String,
         onTime: (@Sendable (Double) -> Void)? = nil) {
        self.output = output; self.input = input; self.onTime = onTime
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    func stop() { lock.lock(); _stopped = true; lock.unlock() }

    /// Pulls samples while the writer wants them; returns when the reader runs dry or on stop.
    func run() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    guard !stopped, let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished()
                        finished = true
                        done.resume()
                        return
                    }
                    onTime?(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                    process?(sample)
                    if !input.append(sample) {
                        input.markAsFinished()
                        finished = true
                        done.resume()
                        return
                    }
                }
            }
        }
    }
}
