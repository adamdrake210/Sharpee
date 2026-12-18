import AppKit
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

    /// Regression (crash 2026-12-13): the recorder's preview made its own layer on the session
    /// from the view, on the main thread, while the camera was starting on the capture queue.
    /// The layer now comes with the capture, already on its session, before anything starts.
    @Test func thePreviewIsOnTheSessionBeforeItStarts() {
        let capture = CameraCapture()
        #expect(capture.previewLayer.session === capture.session)
        #expect(!capture.session.isRunning)
    }

    /// Regression (2026-12-18): the camera's picture froze for half a second, 3–5 times a minute,
    /// with the RØDE in the camera's session (the session repeated pictures to follow the
    /// microphone's clock). The microphone now has a session of its own.
    @Test(.enabled(if: AVCaptureDevice.default(for: .video) != nil && AVCaptureDevice.default(for: .audio) != nil
                   && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                   && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized))
    func theMicrophoneHasItsOwnSession() async throws {
        let camera = try #require(AVCaptureDevice.default(for: .video)), mic = try #require(AVCaptureDevice.default(for: .audio))
        let capture = CameraCapture()
        try await capture.start(camera: camera.uniqueID, microphone: mic.uniqueID)
        defer { capture.stop() }
        let inCamera = capture.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.uniqueID }
        let inMic = capture.micSession.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.uniqueID }
        #expect(inCamera == [camera.uniqueID])
        #expect(inMic == [mic.uniqueID])
        #expect(capture.session.isRunning && capture.micSession.isRunning)
        // Sound only (Voice mode): just the microphone's session runs.
        let voice = CameraCapture()
        try await voice.start(camera: nil, microphone: mic.uniqueID)
        defer { voice.stop() }
        #expect(voice.micSession.isRunning)
        #expect(voice.session.inputs.isEmpty)
    }

    /// Regression (crash 2026-12-13): reopening the recorder after a take makes a new capture
    /// and shows its preview at once, while the camera starts. Shows the preview at different
    /// moments during the start, as the recorder does.
    @Test(.enabled(if: AVCaptureDevice.default(for: .video) != nil && AVCaptureDevice.authorizationStatus(for: .video) == .authorized))
    @MainActor func showingThePreviewWhileStartingDoesntClash() async throws {
        let id = try #require(AVCaptureDevice.default(for: .video)).uniqueID
        for delay in [0.0, 0.01, 0.03, 0.1, 0.3] {
            let capture = CameraCapture()
            async let started: Void = capture.start(camera: id, microphone: nil)
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            let view = NSView()
            view.layer = capture.previewLayer
            view.wantsLayer = true
            try await started
            #expect(capture.session.isRunning)
            capture.stop()
            try await Task.sleep(for: .seconds(0.3))
        }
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
