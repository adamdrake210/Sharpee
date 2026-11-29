import AppKit
import ScreenCaptureKit

/// Records the sound the Mac is playing (a YouTube video, music, another app's sound), for the
/// recorder's "Record computer sound" switch. ScreenCaptureKit captures the sound of everything
/// shown on a display, so this asks for a display but takes no pictures from it (a tiny picture
/// once a second, thrown away). This app's own sound is left out, so the editor's playback
/// doesn't end up in the recording (when recording over playback it's already in the video).
///
/// Uses the same "Screen & System Audio Recording" permission as screen recording. The sound
/// samples carry host-clock times like the camera and screen, so the file lines up with them.
nonisolated final class ComputerSoundCapture: NSObject, @unchecked Sendable, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "VideoEditor.ComputerSound")
    private let lock = NSLock()
    private var _writer: RecordingWriter?
    var writer: RecordingWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
    }
    private var _level: Float = -120
    /// The sound's level in dB (for the meter in the recorder).
    var level: Float { lock.lock(); defer { lock.unlock() }; return _level }
    private(set) var stoppedWithError: Error?

    /// Starts listening (sound is dropped until there's a writer). Any display will do; the main one if none is given.
    func start(display displayID: CGDirectDisplayID?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID ?? CGMainDisplayID() })
                ?? content.displays.first else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "No display to record the computer's sound from."])
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true        // not the editor's own playback
        config.sampleRate = 48_000
        config.channelCount = 2
        // Pictures aren't wanted: the smallest, slowest ones.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        // (A picture output too, so ScreenCaptureKit doesn't log a warning for every dropped picture.)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        let db = Self.peak(sampleBuffer)
        lock.lock(); _level = db; lock.unlock()
        writer?.appendAudio(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { stoppedWithError = error }

    /// The loudest sample in a buffer, in dB (ScreenCaptureKit sends 32-bit float sound).
    private static func peak(_ sample: CMSampleBuffer) -> Float {
        var peak: Float = 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let floats = data.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(buffer.mDataByteSize) / 4 { peak = max(peak, abs(floats[i])) }
            }
        }
        return peak > 0 ? 20 * log10(peak) : -120
    }
}
