import AVFoundation
import EditorCore

/// Writes one take (camera picture + microphone) to a `.mov` file as it's recorded (REC-007,
/// REC-009): HEVC video at the camera's own size, AAC sound.
///
/// - Crash-safe: the file is written in 2-second fragments, so a crash, a power cut or a full
///   disk leaves a playable file up to the last fragment.
/// - Pause leaves no gap: `RecordingClock` re-times every sample, skipping paused time.
/// - Picture and sound stay in sync: both carry capture times on the same clock; the file's
///   time 0 is the first picture, and sound from before it is dropped.
///
/// Everything runs on one serial queue (samples arrive from capture threads).
nonisolated final class RecordingWriter: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "VideoEditor.RecordingWriter")
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var clock = RecordingClock()
    private var finished = false
    private var expectsAudio: Bool
    /// A sound-only file (the computer's sound): no picture; it starts with the first sound.
    let audioOnly: Bool
    private(set) var failure: Error?

    /// `sharedStart` (host-clock seconds): the file's time 0 for a take recorded as several
    /// files at once (screen + camera, REC-006), so they all line up; nil: the first picture.
    /// `audioOnly`: an `.m4a` of sound alone (it needs a `sharedStart` to line up).
    init(url: URL, expectsAudio: Bool, sharedStart: Double? = nil, audioOnly: Bool = false) {
        self.url = url
        self.expectsAudio = expectsAudio || audioOnly
        self.audioOnly = audioOnly
        if let sharedStart { clock.begin(at: sharedStart) }
    }

    /// Seconds recorded so far, at host time `now` (for the timer).
    func recorded(at now: Double) -> Double { queue.sync { clock.recorded(at: now) } }

    func pause(at time: Double) { queue.async { self.clock.pause(at: time) } }
    func resume(at time: Double) { queue.async { self.clock.resume(at: time) } }

    // MARK: Samples

    func appendVideo(_ sample: CMSampleBuffer) {
        queue.async { self.write(sample, video: true) }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        queue.async { self.write(sample, video: false) }
    }

    private func write(_ sample: CMSampleBuffer, video: Bool) {
        guard !finished, failure == nil else { return }
        if audioOnly && video { return }                    // a sound file has no picture
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if writer == nil {
            // The file starts with the first picture (sound before it is dropped); a sound
            // file with the first sound.
            guard video || audioOnly else { return }
            do { try audioOnly ? startAudioOnly(with: sample) : start(with: sample) } catch { failure = error; return }
            clock.begin(at: time)
        }
        guard let writer, writer.status == .writing, let fileTime = clock.fileTime(for: time),
              let input = video ? videoIn : audioIn, input.isReadyForMoreMediaData,
              let retimed = Self.retime(sample, to: fileTime) else { return }
        if !input.append(retimed) { failure = writer.error }
    }

    /// Makes the writer once the first picture shows the size.
    private func start(with sample: CMSampleBuffer) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw CocoaError(.fileWriteUnknown) }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)   // crash-safe
        let pixels = Double(size.width) * Double(size.height)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                // ~40 Mbps for 4K, ~12 Mbps for 1080p: plenty to edit from.
                AVVideoAverageBitRateKey: Int(max(8_000_000, min(45_000_000, pixels * 5))),
            ],
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        if expectsAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 160_000,
            ])
            audio.expectsMediaDataInRealTime = true
            writer.add(audio)
            audioIn = audio
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        videoIn = video
    }

    /// Makes a sound-only writer (AAC in an `.m4a`), stereo if the sound is.
    private func startAudioOnly(with sample: CMSampleBuffer) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)   // crash-safe
        var channels = 2
        if let format = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            channels = max(1, min(2, Int(asbd.mChannelsPerFrame)))
        }
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels == 2 ? 256_000 : 160_000,
        ])
        audio.expectsMediaDataInRealTime = true
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        audioIn = audio
    }

    /// A copy of the sample at a new time in the file.
    private static func retime(_ sample: CMSampleBuffer, to seconds: Double) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample),
                                        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 48_000),
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }

    /// Ends the file. Returns false if nothing was recorded (no picture, or for a sound file no sound, arrived).
    func finish() async -> Bool {
        let writer: AVAssetWriter? = queue.sync {
            finished = true
            videoIn?.markAsFinished()
            audioIn?.markAsFinished()
            return self.writer
        }
        guard let writer else { return false }
        await writer.finishWriting()
        return writer.status == .completed
    }
}
