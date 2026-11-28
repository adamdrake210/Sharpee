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
    /// Cleaned-up sound to use instead of a recording's own (Studio Sound, compressor).
    var voices: [SourceID: URL] = [:]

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
        var sources: [SourceID: LoadedSource] = [:]
        for (id, url) in files { sources[id] = try await LoadedSource.load(url) }
        // Kept for the whole export (see `VoiceProcessor.load`).
        var voiceFiles: [SourceID: LoadedSource] = [:]
        for (id, url) in voices { voiceFiles[id] = await VoiceProcessor.load(url) }
        let voiceTracks = voiceFiles.compactMapValues(\.audio)
        defer { _ = voiceFiles }
        let (composition, videoComposition, audioMix) = try CompositionBuilder.build(resolved, sources: sources, voices: voiceTracks,
                                                                             captions: captions?.isEmpty == false ? captions : nil)
        try? FileManager.default.removeItem(at: destination)

        // Reader: video through our compositor, audio mixed down to PCM.
        let reader = try AVAssetReader(asset: composition)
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
            let a = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            a.audioMix = audioMix                 // scene volumes
            a.alwaysCopiesSampleData = false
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
        writer.startSession(atSourceTime: .zero)

        // Video and audio are pulled in parallel, each on its own queue; the writer interleaves.
        let duration = resolved.duration
        let videoPipe = ExportPipe(output: videoOut, input: videoIn, label: "export.video") { t in
            progress(min(1, t / duration))
        }
        let audioPipe = audioOut.flatMap { o in audioIn.map { ExportPipe(output: o, input: $0, label: "export.audio") } }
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
