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

    /// How much picture the file is missing: stretches where no picture arrived from the
    /// camera, or arrived while the writer was still busy with earlier ones. The video holds
    /// still there while the sound carries on.
    struct PictureReport: Equatable, Sendable {
        /// Holes of more than about two frames.
        var gaps = 0
        /// Seconds of picture missing in them, in total.
        var missing = 0.0
        /// Pictures thrown away because the writer (the disk or the encoder) couldn't keep up.
        var writerDropped = 0
        /// Pictures the camera itself said it dropped (`captureOutput(_:didDrop:)`).
        var cameraDropped = 0
    }
    private var report = PictureReport()
    /// The file time of the last picture written, and how long a picture lasts.
    private var lastPicture: Double?
    private var frameTime = 1.0 / 30
    /// Samples waiting while the writer is busy (in order). A short hiccup of the disk or the
    /// encoder used to throw these away: now they wait and are written once it catches up.
    private var waiting: [(sample: CMSampleBuffer, video: Bool)] = []
    /// Up to 2 seconds of pictures can wait. 12 (0.4 s) wasn't enough: a 4K take on a Mac
    /// short of memory had the encoder stall for about a second, 11 times, and lost 81
    /// pictures (2026-12-17).
    static let maxWaiting = 60
    /// The camera only has a few picture buffers, and holding them all would make it drop
    /// pictures instead: past this many waiting, each new picture is copied into the writer's
    /// own memory and the camera gets its buffer back.
    static let cameraBuffersHeld = 4

    #if DEBUG
    /// Tests: the writer acts as if the encoder were stalled (nothing is written while true).
    func pretendBusy(_ busy: Bool) { queue.async { self.busyForTests = busy } }
    private var busyForTests = false
    #endif

    /// What's missing from the pictures so far.
    var pictureReport: PictureReport { queue.sync { report } }

    /// The camera dropped a picture (late, or out of buffers).
    func cameraDroppedPicture() { queue.async { if self.writer != nil, !self.finished { self.report.cameraDropped += 1 } } }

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
            do { try audioOnly ? startAudioOnly(with: sample) : start(with: sample) } catch { failure = error; release(); return }
            clock.begin(at: time)
        }
        guard let writer, writer.status == .writing, let fileTime = clock.fileTime(for: time),
              let retimed = Self.retime(sample, to: fileTime) else { return }
        guard (video ? videoIn : audioIn) != nil else { return }
        let held = video && waiting.filter(\.video).count >= Self.cameraBuffersHeld
        waiting.append((held ? (Self.ownCopy(of: retimed) ?? retimed) : retimed, video))
        flushWaiting()
        // Still busy and too many waiting: the oldest pictures go (sound is tiny, so it waits).
        while waiting.filter(\.video).count > Self.maxWaiting, let i = waiting.firstIndex(where: \.video) {
            waiting.remove(at: i)
            report.writerDropped += 1
        }
    }

    /// Writes the waiting samples, in order, for as long as the writer takes them.
    private func flushWaiting() {
        guard let writer else { return }
        #if DEBUG
        if busyForTests { return }
        #endif
        while let next = waiting.first {
            guard let input = next.video ? videoIn : audioIn else { waiting.removeFirst(); continue }
            guard input.isReadyForMoreMediaData else { return }
            waiting.removeFirst()
            if next.video { notePicture(at: CMSampleBufferGetPresentationTimeStamp(next.sample).seconds, sample: next.sample) }
            if !input.append(next.sample) { failure = writer.error; waiting = []; return }
        }
    }

    /// Notes a picture going into the file, counting any hole before it.
    private func notePicture(at time: Double, sample: CMSampleBuffer) {
        let duration = CMSampleBufferGetDuration(sample).seconds
        if duration.isFinite, duration > 0.001, duration < 0.2 { frameTime = duration }
        if let last = lastPicture, time - last > frameTime * 2.5 {
            report.gaps += 1
            report.missing += time - last - frameTime
        }
        lastPicture = max(lastPicture ?? time, time)
    }

    // MARK: One writer per file

    /// Files being written now. Two writers on one file must never happen (a take that kept
    /// recording into "Take 2.mov" after it was stopped, 2026-12-13); the second one refuses.
    private static let inUseLock = NSLock()
    nonisolated(unsafe) private static var inUse: Set<String> = []

    /// Claims the file for this writer; false if it exists already or another writer has it.
    private func claim() -> Bool {
        Self.inUseLock.withLock {
            let path = url.standardizedFileURL.path
            guard !Self.inUse.contains(path), !FileManager.default.fileExists(atPath: path) else { return false }
            Self.inUse.insert(path)
            claimed = true
            return true
        }
    }

    private var claimed = false

    private func release() {
        guard claimed else { return }
        claimed = false
        _ = Self.inUseLock.withLock { Self.inUse.remove(url.standardizedFileURL.path) }
    }

    /// Makes the writer once the first picture shows the size.
    private func start(with sample: CMSampleBuffer) throws {
        guard claim() else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path]) }
        guard let format = CMSampleBufferGetFormatDescription(sample) else { release(); throw CocoaError(.fileWriteUnknown) }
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
        guard claim() else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path]) }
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

    /// The picture copied into new memory (same size, pixel format, colour and timing), so the
    /// camera's own buffer can go back to it. nil if it can't be copied.
    static func ownCopy(of sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let source = CMSampleBufferGetImageBuffer(sample) else { return nil }
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary   // the encoder's favourite kind of memory
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source),
                            CVPixelBufferGetPixelFormatType(source), attributes, &made)
        guard let copy = made else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        // Row by row: the two buffers may pad their rows differently.
        func copyRows(from: UnsafeMutableRawPointer?, _ fromRow: Int, to: UnsafeMutableRawPointer?, _ toRow: Int, rows: Int) -> Bool {
            guard let from, let to else { return false }
            let width = min(fromRow, toRow)
            for row in 0..<rows { memcpy(to + row * toRow, from + row * fromRow, width) }
            return true
        }
        if CVPixelBufferIsPlanar(source) {
            for plane in 0..<CVPixelBufferGetPlaneCount(source) {
                guard copyRows(from: CVPixelBufferGetBaseAddressOfPlane(source, plane), CVPixelBufferGetBytesPerRowOfPlane(source, plane),
                               to: CVPixelBufferGetBaseAddressOfPlane(copy, plane), CVPixelBufferGetBytesPerRowOfPlane(copy, plane),
                               rows: CVPixelBufferGetHeightOfPlane(source, plane)) else { return nil }
            }
        } else {
            guard copyRows(from: CVPixelBufferGetBaseAddress(source), CVPixelBufferGetBytesPerRow(source),
                           to: CVPixelBufferGetBaseAddress(copy), CVPixelBufferGetBytesPerRow(copy),
                           rows: CVPixelBufferGetHeight(source)) else { return nil }
        }
        CVBufferPropagateAttachments(source, copy)                                    // colour space, HDR info
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: copy, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample),
                                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: copy, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &out)
        return out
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
        // Anything still waiting is written first (for up to 2 s while the writer catches up).
        for _ in 0..<100 {
            let left: Bool = queue.sync { flushWaiting(); return !waiting.isEmpty && failure == nil }
            guard left else { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let writer: AVAssetWriter? = queue.sync {
            finished = true
            report.writerDropped += waiting.filter(\.video).count
            waiting = []
            videoIn?.markAsFinished()
            audioIn?.markAsFinished()
            return self.writer
        }
        guard let writer else { return false }
        await writer.finishWriting()
        queue.sync { release() }
        return writer.status == .completed
    }
}
