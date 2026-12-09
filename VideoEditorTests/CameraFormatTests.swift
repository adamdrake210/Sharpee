import AVFoundation
import CoreMedia
import Testing
@testable import VideoEditor

/// Picking the camera's format (REC-007).
struct CameraFormatTests {
    private func choice(_ w: Int32, _ h: Int32, _ rates: [(Double, Double)]) -> FormatChoice {
        FormatChoice(size: CMVideoDimensions(width: w, height: h), rates: rates)
    }

    /// Regression: the DJI Osmo Pocket 4P reports 30 fps as 30.00003, so no format passed and
    /// the camera stayed on its first one (1080×1920 portrait), small in the middle of the preview.
    @Test func osmoPocketGets4K() {
        let thirty = (30.00003000003, 30.00003000003), others = [(25.0, 25.0), (24.0000384, 24.0000384)]
        let formats = [choice(1080, 1920, [thirty] + others), choice(1728, 3072, [thirty] + others),
                       choice(1920, 1080, [thirty] + others), choice(3840, 2160, [thirty] + others)]
        #expect(FormatChoice.best(formats) == 3)
    }

    @Test func skipsFormatsWiderThan4KOrWithout30fps() {
        let formats = [choice(1920, 1080, [(1, 30)]), choice(4096, 2160, [(1, 30)]), choice(2560, 1440, [(60, 60)])]
        #expect(FormatChoice.best(formats) == 0)
        #expect(FormatChoice.best([choice(1920, 1080, [(25, 25)])]) == nil)
    }

    @Test func prefersLandscapeOnATie() {
        #expect(FormatChoice.best([choice(1080, 1920, [(30, 30)]), choice(1920, 1080, [(30, 30)])]) == 1)
    }

    /// Regression: the format was chosen, then the capture session put the camera back on its
    /// own default when it started (the Osmo Pocket's 1080×1920 portrait, small in the middle
    /// of the preview). Needs a real external camera, so it only runs with one plugged in (it
    /// turns it on for a moment).
    @Test(.enabled(if: Self.externalCamera != nil && AVCaptureDevice.authorizationStatus(for: .video) == .authorized))
    func theChosenFormatSurvivesStarting() async throws {
        let camera = try #require(Self.externalCamera)
        let choices = camera.formats.map {
            FormatChoice(size: CMVideoFormatDescriptionGetDimensions($0.formatDescription),
                         rates: $0.videoSupportedFrameRateRanges.map { ($0.minFrameRate, $0.maxFrameRate) })
        }
        let best = try #require(FormatChoice.best(choices))
        let capture = CameraCapture()
        try await capture.start(camera: camera.uniqueID, microphone: nil)
        defer { capture.stop() }
        try await Task.sleep(for: .seconds(2))
        let active = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        #expect(active.width == choices[best].size.width && active.height == choices[best].size.height,
                "\(camera.localizedName): \(active.width)×\(active.height)")
    }

    /// Regression: opening the recorder could start the camera twice at once; the second set-up
    /// changed the session while the first was still starting it, which crashed ("Collection was
    /// mutated while being enumerated") or left the camera on its small default format.
    @Test(.enabled(if: Self.externalCamera != nil && AVCaptureDevice.authorizationStatus(for: .video) == .authorized))
    func twoStartsAtOnceDontClash() async throws {
        let camera = try #require(Self.externalCamera)
        let choices = camera.formats.map {
            FormatChoice(size: CMVideoFormatDescriptionGetDimensions($0.formatDescription),
                         rates: $0.videoSupportedFrameRateRanges.map { ($0.minFrameRate, $0.maxFrameRate) })
        }
        let best = try #require(FormatChoice.best(choices))
        let id = camera.uniqueID
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? AVCaptureDevice.default(for: .audio)?.uniqueID : nil
        // The second start comes while the first is still turning the camera on.
        for delay in [0.01, 0.03, 0.1, 0.2, 0.4] {
            let capture = CameraCapture()
            async let first: Void = capture.start(camera: id, microphone: mic)
            try await Task.sleep(for: .seconds(delay))
            try await capture.start(camera: id, microphone: mic)
            try await first
            try await Task.sleep(for: .seconds(1.5))
            let active = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
            #expect(active.width == choices[best].size.width && active.height == choices[best].size.height,
                    "\(camera.localizedName) after \(delay) s: \(active.width)×\(active.height)")
            capture.stop()
            try await Task.sleep(for: .seconds(0.5))
        }
    }

    nonisolated static var externalCamera: AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            .devices.first { !$0.localizedName.contains("Virtual") }
    }
}

/// Regression: an Osmo Pocket over USB with a RØDE microphone recorded with the lips trailing
/// the words: its pictures arrive late, and nothing asked for the clap check that corrects it.
/// The recorder now says so whenever a camera hasn't been checked with a separate microphone.
struct CameraSyncPromptTests {
    @Test func aSeparateMicrophoneNeedsTheClapCheck() {
        #expect(!Recorder.sameDevice(camera: "OsmoPocket4P UVC Camera", microphone: "RØDE PodMic USB"))
        #expect(!Recorder.sameDevice(camera: "MacBook Pro Camera", microphone: "RØDE PodMic USB"))
        // An iPhone's own camera and microphone travel together.
        #expect(Recorder.sameDevice(camera: "Adam’s iPhone 16 Camera", microphone: "Adam’s iPhone 16 Microphone"))
        #expect(!Recorder.sameDevice(camera: "", microphone: ""))
    }
}
