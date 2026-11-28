import AVFoundation
import AppKit
import Observation
import EditorCore

/// Recording with the camera (REC-001 Camera mode, REC-002…005, REC-007…009): pick the camera
/// (an iPhone or a webcam) and microphone, see yourself, count down 3-2-1, record (pause and
/// resume as you like), stop. The take is saved into the project's `recordings` folder as it's
/// recorded, then placed into the scene at the playhead or as a layer, and transcribed.
@MainActor
@Observable
final class Recorder {
    enum Phase: Equatable { case idle, previewing, countdown(Int), recording, paused, finishing }

    let devices = CaptureDevices()
    private(set) var phase: Phase = .idle
    /// Seconds recorded so far.
    private(set) var elapsed: Double = 0
    /// Microphone level in dB (for the meter).
    private(set) var level: Float = -120
    /// Why it can't record (no permission, no camera…), shown in the panel.
    var problem: String?
    /// Getting low on disk space.
    private(set) var diskWarning: String?

    // The choices, remembered between recordings.
    var cameraID: String? { didSet { UserDefaults.standard.set(cameraID, forKey: "RecorderCamera"); restartPreview() } }
    var micID: String? { didSet { UserDefaults.standard.set(micID, forKey: "RecorderMic"); restartPreview() } }
    var placement: RecordingPlacement = RecordingPlacement(rawValue: UserDefaults.standard.string(forKey: "RecorderPlacement") ?? "") ?? .scene {
        didSet { UserDefaults.standard.set(placement.rawValue, forKey: "RecorderPlacement") }
    }
    var sound: RecordingSound = RecordingSound(rawValue: UserDefaults.standard.string(forKey: "RecorderSound") ?? "") ?? .keepScene {
        didSet { UserDefaults.standard.set(sound.rawValue, forKey: "RecorderSound") }
    }

    /// The live camera (for the preview).
    private(set) var capture: CameraCapture?
    @ObservationIgnored private var writer: RecordingWriter?
    @ObservationIgnored private var testSource: TestPatternSource?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private weak var session: EditorSession?
    /// Where the take goes (the playhead when recording started).
    @ObservationIgnored private var startTime: Double = 0
    @ObservationIgnored private var restarting = false

    /// Below this, a warning; below the second, recording stops by itself (REC-009).
    static let lowDisk: Int64 = 2_000_000_000, criticalDisk: Int64 = 300_000_000

    init() {
        cameraID = UserDefaults.standard.string(forKey: "RecorderCamera")
        micID = UserDefaults.standard.string(forKey: "RecorderMic")
    }

    var isRecording: Bool { phase == .recording || phase == .paused || phase == .finishing }

    // MARK: Opening and closing

    /// Opens the recorder: asks for camera and microphone permission if needed, picks devices
    /// (the remembered ones, else an iPhone camera if there is one), and starts the preview.
    func open(for session: EditorSession) async {
        self.session = session
        problem = nil
        guard session.packageURL != nil else { problem = "Open or create a project to record into."; return }
        devices.refresh()
        guard await Self.allowed(.video) else {
            problem = "Video Editor isn't allowed to use the camera. Turn it on in System Settings ▸ Privacy & Security ▸ Camera."
            return
        }
        guard await Self.allowed(.audio) else {
            problem = "Video Editor isn't allowed to use the microphone. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."
            return
        }
        restarting = true
        if cameraID == nil || !devices.cameras.contains(where: { $0.id == cameraID }) {
            let iPhone = CaptureDevices.cameraDevices().first { $0.deviceType == .continuityCamera }
            cameraID = (iPhone ?? CaptureDevices.cameraDevices().first)?.uniqueID
        }
        if micID == nil || !devices.microphones.contains(where: { $0.id == micID }) {
            micID = AVCaptureDevice.default(for: .audio)?.uniqueID ?? devices.microphones.first?.id
        }
        restarting = false
        phase = .previewing
        startPreview()
        checkDisk()
    }

    /// Closes the recorder (not while recording).
    func close() {
        guard !isRecording else { return }
        ticker?.invalidate(); ticker = nil
        capture?.stop()
        capture = nil
        phase = .idle
    }

    private static func allowed(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)   // macOS asks once
        default: return false
        }
    }

    private func startPreview() {
        guard phase == .previewing else { return }
        let capture = self.capture ?? CameraCapture()
        do {
            try capture.start(camera: cameraID, microphone: micID)
            self.capture = capture
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        startTicker()
    }

    private func restartPreview() {
        guard !restarting, phase == .previewing else { return }
        startPreview()
    }

    // MARK: Recording

    /// Record (⌘⇧R): 3-2-1, then records.
    func record() {
        guard phase == .previewing, problem == nil, let session, session.packageURL != nil else { return }
        startTime = session.playhead
        Task {
            for n in [3, 2, 1] {
                phase = .countdown(n)
                try? await Task.sleep(for: .seconds(1))
                guard case .countdown = phase else { return }       // cancelled
            }
            begin()
        }
    }

    /// Starts writing the take.
    private func begin() {
        guard let url = newTakeURL() else { phase = .previewing; return }
        let writer = RecordingWriter(url: url, expectsAudio: micID != nil || testSource != nil)
        self.writer = writer
        capture?.writer = writer
        testSource?.writer = writer
        elapsed = 0
        phase = .recording
    }

    func cancelCountdown() { if case .countdown = phase { phase = .previewing } }

    func pauseOrResume() {
        guard let writer else { return }
        let now = clockNow
        if phase == .recording { writer.pause(at: now); phase = .paused }
        else if phase == .paused { writer.resume(at: now); phase = .recording }
    }

    /// Stops, finishes the file and places the take (one undo step), then transcription starts.
    func stop() async {
        guard phase == .recording || phase == .paused, let writer else { return }
        phase = .finishing
        capture?.writer = nil
        testSource?.stop()
        let ok = await writer.finish()
        self.writer = nil
        if ok, let session {
            await session.placeRecording(writer.url, placement: placement, sound: sound, at: startTime)
        } else {
            problem = writer.failure?.localizedDescription ?? "Nothing was recorded (no picture arrived from the camera)."
        }
        phase = testSource == nil ? .previewing : .idle
        testSource = nil
    }

    /// recordings/Take 3.mov in the open project.
    private func newTakeURL() -> URL? {
        guard let package = session?.packageURL else { return nil }
        let folder = package.appending(path: "recordings")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var n = 1
        while FileManager.default.fileExists(atPath: folder.appending(path: "Take \(n).mov").path) { n += 1 }
        return folder.appending(path: "Take \(n).mov")
    }

    private var clockNow: Double {
        capture?.now ?? CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    // MARK: Timer, meter, disk

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private var ticks = 0
    private func tick() {
        level = capture?.level ?? -120
        if let writer { elapsed = writer.recorded(at: clockNow) }
        ticks += 1
        if ticks % 50 == 0 { checkDisk() }              // every 5 s
    }

    private func checkDisk() {
        guard let package = session?.packageURL,
              let free = try? package.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage else { return }
        if free < Self.criticalDisk, isRecording {
            diskWarning = "The disk is full, so the recording was stopped (everything up to now is saved)."
            Task { await stop() }
        } else if free < Self.lowDisk {
            diskWarning = "Only \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free on this disk."
        } else {
            diskWarning = nil
        }
    }

    // MARK: Testing without a camera

    /// `-testRecordFake "3,2,3"`: records a test pattern (no camera or microphone) for 3 s,
    /// pauses 2 s, records 3 s more, stops and places it, as Record ▸ Camera would.
    func testRecord(_ steps: [Double], session: EditorSession) async {
        self.session = session
        startTime = session.playhead
        let source = TestPatternSource()
        testSource = source
        source.start()
        begin()
        startTicker()
        for (i, seconds) in steps.enumerated() {
            if i > 0 { pauseOrResume() }
            try? await Task.sleep(for: .seconds(seconds))
        }
        if phase == .paused { pauseOrResume() }
        await stop()
    }
}

extension EditorSession {
    /// Adds a finished take to the project and puts it into the video (REC-002…004).
    func placeRecording(_ url: URL, placement: RecordingPlacement, sound: RecordingSound, at time: Double) async {
        guard let packageURL else { return }
        do {
            var source = try await MediaFiles.probe(url)
            // It lives inside the project (recordings/…), not referenced from elsewhere.
            let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
            source.location = .recorded(relativePath: relative)
            source.name = url.deletingPathExtension().lastPathComponent
            perform(Recordings.placeOperations(source, placement: placement, sound: sound, at: time, video: videoID, project: project),
                    label: "Record \"\(source.name)\"")
            seek(to: time + 0.01)
        } catch {
            lastError = "The recording was saved (\(url.lastPathComponent) in the project's recordings folder) but couldn't be added: \(error.localizedDescription)"
        }
    }

    /// Moves a recording between the scene and a layer (REC-005).
    func switchRecordingPlacement(_ source: SourceID) {
        guard let media = project.source(source),
              let now = Recordings.placement(of: source, in: video) else { return }
        perform(Recordings.switchOperations(media, sound: recorder.sound, video: videoID, project: project),
                label: now == .scene ? "Make recording a layer" : "Put recording into the scene")
    }
}
