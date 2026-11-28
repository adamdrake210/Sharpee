import AVFoundation

/// The live camera and microphone (REC-001 Camera mode): an `AVCaptureSession` with the chosen
/// devices, showing a preview, and handing every picture and sound sample to the writer while
/// recording. Picks the camera's best format up to 4K at 30 fps (REC-007).
nonisolated final class CameraCapture: NSObject, @unchecked Sendable,
                                       AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "VideoEditor.CameraCapture")
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private let lock = NSLock()
    private var _writer: RecordingWriter?
    /// Samples go here while recording (nil: just previewing).
    var writer: RecordingWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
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
    func start(camera cameraID: String?, microphone micID: String?) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        if let cameraID {
            guard let camera = AVCaptureDevice(uniqueID: cameraID) else { throw Failure.noCamera }
            Self.chooseBestFormat(camera)
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else { throw Failure.cantUse(camera.localizedName) }
            session.addInput(input)
            // Pictures as the camera gives them (10-bit/HDR stays as it is; the writer encodes HEVC).
            videoOut.alwaysDiscardsLateVideoFrames = false
            videoOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        }
        if let micID, let mic = AVCaptureDevice(uniqueID: micID) {
            let input = try AVCaptureDeviceInput(device: mic)
            guard session.canAddInput(input) else { throw Failure.cantUse(mic.localizedName) }
            session.addInput(input)
            audioOut.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
        }
        let session = self.session
        queue.async { if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        let session = self.session
        queue.async { session.stopRunning() }
    }

    /// The highest-resolution format up to 3840 wide that can do 30 fps, at 30 fps.
    static func chooseBestFormat(_ camera: AVCaptureDevice) {
        let candidates = camera.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return size.width <= 3840 && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        guard let best = candidates.max(by: { a, b in
            let x = CMVideoFormatDescriptionGetDimensions(a.formatDescription), y = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            return Int(x.width) * Int(x.height) < Int(y.width) * Int(y.height)
        }), (try? camera.lockForConfiguration()) != nil else { return }
        camera.activeFormat = best
        camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        camera.unlockForConfiguration()
    }

    /// The current time on the clock the samples carry (to pause and resume at).
    var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }   // samples are re-timed to it

    /// How loud the microphone is now, in dB (about -60 silent … 0 full), for the meter.
    var level: Float {
        audioOut.connections.first?.audioChannels.map(\.averagePowerLevel).max() ?? -120
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let writer else { return }
        // Times on the host clock, like the screen's, so a Screen & Camera take lines up.
        let sample = Self.onHostClock(sampleBuffer, from: session.synchronizationClock) ?? sampleBuffer
        if output === videoOut { writer.appendVideo(sample) } else { writer.appendAudio(sample) }
    }

    /// The sample re-timed from the capture session's clock to the host clock (usually the same
    /// clock already, in which case it's returned as it is).
    static func onHostClock(_ sample: CMSampleBuffer, from clock: CMClock?) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        guard let clock, clock != host else { return sample }
        let pts = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sample), from: clock, to: host)
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }
}
