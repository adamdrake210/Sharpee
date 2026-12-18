import AVFoundation
import EditorCore

/// The live camera and microphone (REC-001 Camera mode): an `AVCaptureSession` with the chosen
/// devices, showing a preview, and handing every picture and sound sample to the writer while
/// recording. Picks the camera's best format up to 4K at 30 fps (REC-007).
nonisolated final class CameraCapture: NSObject, @unchecked Sendable,
                                       AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// The camera's session (the preview shows it).
    let session: AVCaptureSession
    /// The microphone's own session. Not the camera's: with the RØDE in the same session as
    /// the Osmo, the session kept the camera in step with the microphone's clock by sending the
    /// same picture again, 4–8 times in a row, 3–5 times a minute: the picture froze for a
    /// moment while the sound carried on (2026-12-18, measured outside Sharpee too). In its own
    /// session each device keeps its own clock; both are re-timed to the host clock anyway.
    let micSession = AVCaptureSession()
    /// Whether the microphone is in `micSession` (on `queue`); a phone's sound comes with its
    /// picture, in `session`.
    private var micApart = false
    /// The live picture for the recorder. Made here, together with the session, before anything
    /// can start it: attaching a preview layer changes the session, and doing that from the view
    /// (on the main thread) while `startRunning` was going on `queue` crashed ("Collection was
    /// mutated while being enumerated"), most often when reopening the recorder after a take.
    let previewLayer: AVCaptureVideoPreviewLayer
    private let queue = DispatchQueue(label: "VideoEditor.CameraCapture")
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    /// A plugged-in phone's sound, played on the Mac as it comes in. The phone goes silent while
    /// its screen is recorded (its sound comes to the Mac), so without this you can't hear the
    /// app you're using. (AVFoundation plays it straight to the Mac's sound output.)
    private let hearing = AVCaptureAudioPreviewOutput()
    private var _hearVolume: Float = 1
    /// How loud the phone is played on the Mac (0 = not at all).
    var hearVolume: Float {
        get { lock.lock(); defer { lock.unlock() }; return _hearVolume }
        set {
            lock.lock(); _hearVolume = newValue; lock.unlock()
            hearing.volume = newValue
        }
    }
    private let lock = NSLock()
    private var _writer: RecordingWriter?
    /// Samples go here while recording (nil: just previewing).
    var writer: RecordingWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
    }

    private var _onAudio: (@Sendable (CMSampleBuffer) -> Void)?
    /// Also gets every microphone sample, recording or not (the teleprompter listens to it).
    var onAudio: (@Sendable (CMSampleBuffer) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onAudio }
        set { lock.lock(); _onAudio = newValue; lock.unlock() }
    }

    private var _pictureDelay = 0.0
    /// How late this camera's pictures arrive (seconds), measured with a clap (`SyncCheck`).
    /// Pictures are timed this much earlier, so they line up with the microphone (and the screen).
    var pictureDelay: Double {
        get { lock.lock(); defer { lock.unlock() }; return _pictureDelay }
        set { lock.lock(); _pictureDelay = newValue; lock.unlock() }
    }

    // Readings collected during a sync check (on `queue`).
    private var checking = false
    private var checkSound: [SyncCheck.Level] = []
    private var checkMotion: [SyncCheck.Level] = []
    private var lastLuma: [UInt8] = []

    override init() {
        let session = AVCaptureSession()
        self.session = session
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        super.init()
    }

    enum Failure: LocalizedError {
        case noCamera, cantUse(String)
        var errorDescription: String? {
            switch self {
            case .noCamera: "That camera isn't available. Is the iPhone nearby, unlocked and on the same Apple Account?"
            case .cantUse(let name): "Couldn't use \(name)."
            }
        }
    }

    /// Sets up the session with these devices (camera and/or microphone) and starts the preview.
    /// Everything runs on `queue`, one start after another: a second start (the recorder can ask
    /// twice as it opens) must not change the session while `startRunning` is still going, which
    /// crashes ("Collection was mutated while being enumerated") or leaves the camera on its
    /// default format.
    func start(camera cameraID: String?, microphone micID: String?) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.startOnQueue(camera: cameraID, microphone: micID)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    /// The IDs the session was last set up with (on `queue`).
    private var current: (camera: String?, microphone: String?)?

    private func startOnQueue(camera cameraID: String?, microphone micID: String?) throws {
        // Already running with these devices: leave it alone (setting it up again would only
        // risk the camera's format).
        if session.isRunning || micSession.isRunning, let current, current.camera == cameraID, current.microphone == micID { return }
        current = nil
        let locked = try configure(camera: cameraID, microphone: micID)
        current = (cameraID, micID)
        if !session.inputs.isEmpty, !session.isRunning { session.startRunning() }
        if micApart, !micSession.isRunning { micSession.startRunning() }
        if !micApart, micSession.isRunning { micSession.stopRunning() }
        // Only now let go of the camera: until the session is running, it would put the
        // camera back on its own default format (the Osmo Pocket's 1080×1920 portrait).
        locked?.unlockForConfiguration()
    }

    /// Sets up the inputs and outputs; returns the camera, still locked on its best format.
    private func configure(camera cameraID: String?, microphone micID: String?) throws -> AVCaptureDevice? {
        session.beginConfiguration()
        micSession.beginConfiguration()
        defer {
            micSession.commitConfiguration()
            session.commitConfiguration()
        }
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        for input in micSession.inputs { micSession.removeInput(input) }
        for output in micSession.outputs { micSession.removeOutput(output) }
        micApart = false

        var locked: AVCaptureDevice?
        // A plugged-in phone's screen (REC-012): one device giving picture and sound together.
        // One input feeds both outputs; its format is left as the phone sends it.
        if let cameraID, cameraID == micID, let phone = AVCaptureDevice(uniqueID: cameraID), phone.hasMediaType(.muxed) {
            let input = try AVCaptureDeviceInput(device: phone)
            guard session.canAddInput(input) else { throw Failure.cantUse(phone.localizedName) }
            session.addInput(input)
            videoOut.alwaysDiscardsLateVideoFrames = false
            videoOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
            audioOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
            hearing.volume = hearVolume
            if session.canAddOutput(hearing) { session.addOutput(hearing) }
            return nil
        }
        if let cameraID {
            guard let camera = AVCaptureDevice(uniqueID: cameraID) else { throw Failure.noCamera }
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else { throw Failure.cantUse(camera.localizedName) }
            session.addInput(input)
            // The format is set with the camera in the session and kept locked until the session
            // runs: set any earlier, or let go sooner, and the session's preset replaces it.
            if (try? camera.lockForConfiguration()) != nil {
                Self.chooseBestFormat(camera)
                locked = camera
            }
            // Pictures as the camera gives them (10-bit/HDR stays as it is; the writer encodes HEVC).
            videoOut.alwaysDiscardsLateVideoFrames = false
            videoOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        }
        if let micID, let mic = AVCaptureDevice(uniqueID: micID) {
            let input: AVCaptureDeviceInput
            do { input = try AVCaptureDeviceInput(device: mic) } catch { locked?.unlockForConfiguration(); throw error }
            guard micSession.canAddInput(input) else { locked?.unlockForConfiguration(); throw Failure.cantUse(mic.localizedName) }
            micSession.addInput(input)
            audioOut.setSampleBufferDelegate(self, queue: queue)
            if micSession.canAddOutput(audioOut) { micSession.addOutput(audioOut) }
            micApart = true
        }
        return locked
    }

    func stop() {
        writer = nil              // a stopped camera never feeds a take again
        let session = self.session, micSession = self.micSession
        queue.async {
            session.stopRunning()
            micSession.stopRunning()
        }
    }

    /// The highest-resolution format up to 3840 wide that can do 30 fps, at 30 fps. The caller
    /// holds the camera's configuration lock.
    static func chooseBestFormat(_ camera: AVCaptureDevice) {
        let choices = camera.formats.map { format in
            FormatChoice(size: CMVideoFormatDescriptionGetDimensions(format.formatDescription),
                         rates: format.videoSupportedFrameRateRanges.map { ($0.minFrameRate, $0.maxFrameRate) })
        }
        guard let index = FormatChoice.best(choices) else { return }
        let format = camera.formats[index]
        camera.activeFormat = format
        // Use the camera's own frame time for "30 fps": some report 30.00003 fps, and asking
        // for exactly 1/30 s on those throws (AVFoundation only accepts a supported duration).
        if let range = format.videoSupportedFrameRateRanges.first(where: { FormatChoice.does30($0.minFrameRate, $0.maxFrameRate) }) {
            let duration = range.maxFrameRate <= 30.01 ? range.minFrameDuration : CMTime(value: 1, timescale: 30)
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
        }
    }

    /// The current time on the clock the samples carry (to pause and resume at).
    var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }   // samples are re-timed to it

    /// How loud the microphone is now, in dB (about -60 silent … 0 full), for the meter.
    var level: Float {
        audioOut.connections.first?.audioChannels.map(\.averagePowerLevel).max() ?? -120
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let video = output === videoOut
        if checking { note(sampleBuffer, video: video) }
        if !video { onAudio?(sampleBuffer) }
        guard let writer else { return }
        // Times on the host clock, like the screen's, so a Screen & Camera take lines up;
        // pictures moved earlier by the camera's delay.
        let delay = video ? pictureDelay : 0
        let sample = Self.onHostClock(sampleBuffer, from: clock(video: video), minus: delay) ?? sampleBuffer
        if video { writer.appendVideo(sample) } else { writer.appendAudio(sample) }
    }

    /// The clock a sample was timed on: the microphone's session's for its sound, else the camera's.
    private func clock(video: Bool) -> CMClock? {
        !video && micApart ? micSession.synchronizationClock : session.synchronizationClock
    }

    /// The camera threw a picture away (it came too late, or every picture buffer was in use):
    /// counted, so the take can say why its picture holds still in places.
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOut { writer?.cameraDroppedPicture() }
    }

    // MARK: Sync check (clap in front of the camera)

    /// Starts collecting sound levels and picture movement.
    func beginSyncCheck() {
        queue.async { self.checkSound = []; self.checkMotion = []; self.lastLuma = []; self.checking = true }
    }

    /// For testing (`-testSyncCheck <movie>`): feeds a movie's pictures and sound through the
    /// same readings as a live check, as if the camera and microphone had sent them.
    func testSyncCheck(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        guard let v = try await asset.loadTracks(withMediaType: .video).first,
              let a = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let vOut = AVAssetReaderTrackOutput(track: v, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        let aOut = AVAssetReaderTrackOutput(track: a, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                                                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(vOut); reader.add(aOut)
        reader.startReading()
        beginSyncCheck()
        // (Sound first, then pictures: each list stays in time order.)
        while let sample = aOut.copyNextSampleBuffer() { queue.sync { note(sample, video: false) } }
        while let sample = vOut.copyNextSampleBuffer() { queue.sync { note(sample, video: true) } }
        return try await endSyncCheck()
    }

    /// Stops collecting and measures the picture's delay from the clap.
    func endSyncCheck() async throws -> Double {
        let (sound, motion) = await withCheckedContinuation { done in
            queue.async {
                self.checking = false
                done.resume(returning: (self.checkSound, self.checkMotion))
            }
        }
        return try SyncCheck.pictureDelay(sound: sound, motion: motion)
    }

    /// One sample's readings, timed on the host clock as the camera gave them (no delay taken off).
    private func note(_ raw: CMSampleBuffer, video: Bool) {
        guard let sample = Self.onHostClock(raw, from: clock(video: video), minus: 0) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if video {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
            let luma = Self.luma(pixels)
            if lastLuma.count == luma.count {
                var change = 0
                for i in luma.indices { change += abs(Int(luma[i]) - Int(lastLuma[i])) }
                checkMotion.append(.init(time: time, value: Double(change) / Double(luma.count)))
            }
            lastLuma = luma
        } else {
            checkSound += Self.levels(sample, from: time)
        }
    }

    /// The picture's brightness on a 48×27 grid (enough to see hands moving).
    private static func luma(_ pixels: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pixels)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels) else { return [] }
        let width = planar ? CVPixelBufferGetWidthOfPlane(pixels, 0) : CVPixelBufferGetWidth(pixels)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pixels, 0) : CVPixelBufferGetHeight(pixels)
        let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) : CVPixelBufferGetBytesPerRow(pixels)
        // Bytes per pixel in the brightness plane: 1 (8-bit), 2 (10-bit), or 4 (BGRA: green is near enough).
        let step = planar ? max(1, rowBytes / max(1, width)) : 4
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var out: [UInt8] = []
        out.reserveCapacity(48 * 27)
        for gy in 0..<27 {
            for gx in 0..<48 {
                let x = (gx * width) / 48 + width / 96, y = (gy * height) / 27 + height / 54
                let offset = y * rowBytes + x * step
                // 10-bit: the high byte (little-endian, second byte); BGRA: green (second byte).
                out.append(step == 1 ? bytes[offset] : bytes[offset + 1])
            }
        }
        return out
    }

    /// Sound levels every 5 ms through the buffer (loudest sample, 0…1).
    private static func levels(_ sample: CMSampleBuffer, from time: Double) -> [SyncCheck.Level] {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return [] }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bits = Int(asbd.mBitsPerChannel)
        let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
        var out: [SyncCheck.Level] = []
        try? sample.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let channels = max(1, Int(buffer.mNumberChannels))
            let count = Int(buffer.mDataByteSize) / max(1, bits / 8)
            func value(_ i: Int) -> Double {
                if isFloat && bits == 32 { return Double(abs(data.assumingMemoryBound(to: Float.self)[i])) }
                if bits == 16 { return Double(abs(Int(data.assumingMemoryBound(to: Int16.self)[i]))) / 32768 }
                if bits == 32 { return Double(abs(Int(data.assumingMemoryBound(to: Int32.self)[i]))) / 2_147_483_648 }
                return 0
            }
            let chunk = max(channels, Int(rate * 0.005) * channels)
            var i = 0
            while i < count {
                var peak = 0.0
                for j in i..<min(count, i + chunk) { peak = max(peak, value(j)) }
                out.append(.init(time: time + Double(i / channels) / rate, value: peak))
                i += chunk
            }
        }
        return out
    }

    /// The sample re-timed from the capture session's clock to the host clock (usually the same
    /// clock already, in which case it's returned as it is).
    /// `minus`: seconds to take off (a late camera's delay).
    static func onHostClock(_ sample: CMSampleBuffer, from clock: CMClock?, minus delay: Double) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        if (clock == nil || clock == host) && delay == 0 { return sample }
        var pts = CMSampleBufferGetPresentationTimeStamp(sample)
        if let clock, clock != host { pts = CMSyncConvertTime(pts, from: clock, to: host) }
        if delay != 0 { pts = pts - CMTime(seconds: delay, preferredTimescale: 1_000_000) }
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }
}

/// Picks a camera format (REC-007), kept apart from AVCaptureDevice so it can be tested.
nonisolated struct FormatChoice {
    let size: CMVideoDimensions
    /// The frame-rate ranges it supports (min, max fps).
    let rates: [(Double, Double)]

    /// Whether a frame-rate range includes 30 fps. With a little slack: cameras such as the
    /// DJI Osmo Pocket report "30.00003…30.00003", which isn't exactly 30.
    static func does30(_ min: Double, _ max: Double) -> Bool {
        min <= 30.01 && max >= 29.99
    }

    /// The index of the largest format up to 3840 wide that can do 30 fps (on a tie in size,
    /// the landscape one), or nil if none can.
    static func best(_ choices: [FormatChoice]) -> Int? {
        func area(_ c: FormatChoice) -> Int { Int(c.size.width) * Int(c.size.height) }
        let usable = choices.indices.filter { i in
            choices[i].size.width <= 3840 && choices[i].rates.contains { does30($0.0, $0.1) }
        }
        return usable.max { a, b in
            let x = choices[a], y = choices[b]
            if area(x) != area(y) { return area(x) < area(y) }
            return x.size.width < y.size.width
        }
    }
}
