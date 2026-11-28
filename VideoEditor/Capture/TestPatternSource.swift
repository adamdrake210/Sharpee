import AVFoundation
import CoreVideo

/// For testing the recorder without a camera or microphone (`-testRecordFake`): a 1920×1080
/// picture that changes colour every second and a 440 Hz tone, 30 pictures and 48,000 sound
/// samples a second, timed on the host clock like real capture, fed to the same writer.
nonisolated final class TestPatternSource: @unchecked Sendable {
    /// Picture size, and whether it makes sound (a pretend screen has none).
    let width: Int, height: Int, withSound: Bool
    init(width: Int = 1920, height: Int = 1080, withSound: Bool = true) {
        self.width = width; self.height = height; self.withSound = withSound
    }
    private let queue = DispatchQueue(label: "VideoEditor.TestPattern")
    private var timer: DispatchSourceTimer?
    private var frame = 0
    private var sampleIndex = 0
    weak var writer: RecordingWriter?
    private var audioFormat: CMAudioFormatDescription?

    func start() {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 30)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    /// Host time up to which sound has been made.
    private var audioUntil: CMTime?

    private func tick() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        // The colour follows real time (one per second), however fast frames are made.
        frame = Int((now.seconds - (startTime ?? now.seconds)) * 30)
        if startTime == nil { startTime = now.seconds }
        if let video = makeFrame(at: now) { writer?.appendVideo(video) }
        // Exactly as much sound as time has passed, continuing from the last sample.
        guard withSound else { return }
        let from = audioUntil ?? now
        let count = Int(((now - from).seconds * 48_000).rounded())
        if count > 0, let audio = makeAudio(at: from, count: count) {
            writer?.appendAudio(audio)
            audioUntil = from + CMTime(value: CMTimeValue(count), timescale: 48_000)
        } else if audioUntil == nil {
            audioUntil = now
        }
    }
    private var startTime: Double?

    private func makeFrame(at time: CMTime) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        let colours: [(UInt8, UInt8, UInt8)] = [(200, 40, 40), (40, 160, 60), (40, 70, 200), (220, 200, 40)]
        let (r, g, b) = colours[(frame / 30) % colours.count]
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        // One row, copied to every row (fast enough for 30 frames a second).
        var row = [UInt8](repeating: 255, count: width * 4)
        for x in 0..<width { row[x * 4] = b; row[x * 4 + 1] = g; row[x * 4 + 2] = r }
        for y in 0..<height { row.withUnsafeBytes { _ = memcpy(base + y * rowBytes, $0.baseAddress!, width * 4) } }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format!,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private func makeAudio(at time: CMTime, count: Int) -> CMSampleBuffer? {
        guard let audioFormat else { return nil }
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count { samples[i] = 0.3 * sin(2 * .pi * 440 * Float(sampleIndex + i) / 48_000) }
        sampleIndex += count
        var block: CMBlockBuffer?
        let bytes = count * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let block else { return nil }
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: audioFormat,
                                                             sampleCount: count, presentationTimeStamp: time,
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }
}
