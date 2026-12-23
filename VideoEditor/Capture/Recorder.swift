import AVFoundation
import AppKit
import Observation
import EditorCore

/// Recording (REC-001…009) in three modes:
/// - **Camera**: camera + microphone, one file.
/// - **Screen & Camera**: the screen and the camera (with the microphone) as two files that start
///   at the same moment (REC-006), placed as the screen with a camera bubble over it.
/// - **Phone & Camera**: an iPhone's screen (plugged in with a cable, with its sound) and the
///   camera (with the microphone) as two files, placed as the phone's screen in the middle over
///   a background, with the camera in a circle on the right (REC-012).
/// - **Screen only**: the screen, with the microphone if wanted.
/// - **Voice only**: just the microphone, for a voiceover: the video plays (silently, unless
///   asked) from the playhead while you talk, and the take goes on a "Voiceover" sound layer
///   there, with the footage's own sound turned down under it if wanted.
///
/// Pick the devices, count down 3-2-1, record (pause and resume as you like), stop. Takes are
/// saved into the project's `recordings` folder as they're recorded, then placed into the scene
/// at the playhead or as layers, and transcribed. While recording the screen the editor window
/// can hide itself; a small floating control (excluded from the recording) and ⌘⇧R (anywhere)
/// stop it.
@MainActor
@Observable
final class Recorder {
    enum Mode: String, CaseIterable { case camera, screenAndCamera, phoneAndCamera, screenOnly, voice
        var name: String {
            switch self {
            case .camera: "Camera"
            case .screenAndCamera: "Screen & Camera"
            case .phoneAndCamera: "Phone & Camera"
            case .screenOnly: "Screen only"
            case .voice: "Voice only"
            }
        }
        var usesCamera: Bool { self == .camera || self == .screenAndCamera || self == .phoneAndCamera }
        /// Records the Mac's screen.
        var usesScreen: Bool { self == .screenAndCamera || self == .screenOnly }
    }

    /// Voice only: what happens to the video's own sound under the voiceover.
    enum FootageSound: String, CaseIterable {
        case keep, lower, mute
        var name: String {
            switch self {
            case .keep: "Keep"
            case .lower: "Lower to 30%"
            case .mute: "Mute"
            }
        }
        /// The footage's volume under the voiceover (nil = unchanged).
        var volume: Double? {
            switch self {
            case .keep: nil
            case .lower: 0.3
            case .mute: 0
            }
        }
    }
    enum Phase: Equatable { case idle, previewing, countdown(Int), recording, paused, finishing }

    let devices = CaptureDevices()
    /// The script to read from while recording (REC-011).
    let prompter = Teleprompter()
    private(set) var displays: [ScreenCapture.Display] = []
    /// Apps and windows that can be recorded instead of a whole display.
    private(set) var apps: [ScreenCapture.Choice] = []
    private(set) var windows: [ScreenCapture.Choice] = []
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
    var mode: Mode = Mode(rawValue: UserDefaults.app.string(forKey: "RecorderMode") ?? "") ?? .camera {
        didSet { UserDefaults.app.set(mode.rawValue, forKey: "RecorderMode"); if oldValue != mode { reopen() } }
    }
    var cameraID: String? { didSet { UserDefaults.app.set(cameraID, forKey: "RecorderCamera"); restartPreview() } }
    var micID: String? { didSet { UserDefaults.app.set(micID, forKey: "RecorderMic"); restartPreview() } }
    /// Phone & Camera: the plugged-in phone whose screen is recorded.
    var phoneID: String? {
        didSet {
            UserDefaults.app.set(phoneID, forKey: "RecorderPhone")
            if oldValue != phoneID, !restarting, phase == .previewing {
                phoneCapture?.stop(); phoneCapture = nil
                Task { await startPreview() }
            }
        }
    }
    var displayID: CGDirectDisplayID? {
        didSet { UserDefaults.app.set(displayID.map { Int($0) }, forKey: "RecorderDisplay"); restartPreview() }
    }
    /// An app or window to record instead of the whole display (nil: the display `displayID`).
    var appOrWindow: ScreenCapture.Target? = UserDefaults.app.string(forKey: "RecorderAppOrWindow").flatMap(ScreenCapture.Target.init(key:)) {
        didSet { UserDefaults.app.set(appOrWindow?.key, forKey: "RecorderAppOrWindow"); if oldValue != appOrWindow { restartPreview() } }
    }

    /// What the screen picker shows and sets: a display, an app or a window.
    var screenTarget: ScreenCapture.Target? {
        get { appOrWindow ?? displayID.map { .display($0) } }
        set {
            switch newValue {
            case .display(let id)?: restarting = true; appOrWindow = nil; restarting = false; displayID = id
            case let other?: appOrWindow = other
            case nil: appOrWindow = nil
            }
        }
    }

    /// Looks again for apps and windows (they come and go).
    func refreshAppsAndWindows() async {
        guard let found = try? await ScreenCapture.appsAndWindows() else { return }
        apps = found.apps
        windows = found.windows
    }
    var placement: RecordingPlacement = RecordingPlacement(rawValue: UserDefaults.app.string(forKey: "RecorderPlacement") ?? "") ?? .scene {
        didSet { UserDefaults.app.set(placement.rawValue, forKey: "RecorderPlacement") }
    }
    var sound: RecordingSound = RecordingSound(rawValue: UserDefaults.app.string(forKey: "RecorderSound") ?? "") ?? .keepScene {
        didSet { UserDefaults.app.set(sound.rawValue, forKey: "RecorderSound") }
    }
    /// Recording the screen along to playback (REC-010): from where, and (with a selection) to where.
    struct OverPlayback: Equatable { var start: Double; var end: Double? }
    var overPlayback: OverPlayback?
    /// The microphone while recording over playback: off unless switched on (it would pick up
    /// the playback from the speakers; headphones help).
    var overPlaybackMic: Bool = UserDefaults.app.bool(forKey: "RecorderOverPlaybackMic") {
        didSet { UserDefaults.app.set(overPlaybackMic, forKey: "RecorderOverPlaybackMic"); restartPreview() }
    }
    /// When playback and the take started (host-clock seconds), recording over playback.
    @ObservationIgnored private(set) var playbackHostStart: Double = 0
    /// For testing: (playback position, host time) while recording over playback.
    @ObservationIgnored var syncLog: [(player: Double, host: Double)] = []

    /// Also record the sound the Mac is playing (a video in the browser, music, another app), as
    /// a separate sound file placed on a "Computer sound" layer, in any mode.
    var computerSound: Bool = UserDefaults.app.bool(forKey: "RecorderComputerSound") {
        didSet { UserDefaults.app.set(computerSound, forKey: "RecorderComputerSound"); if oldValue != computerSound { reopen() } }
    }
    /// The computer's sound level in dB (for its meter).
    private(set) var computerLevel: Float = -120
    /// Phone & Camera: the phone's own sound level in dB, as it's coming in. (The phone is
    /// silent while it's plugged in and recorded: its sound comes to the Mac instead, so this
    /// meter is the only way to see how loud it is.)
    private(set) var phoneLevel: Float = -120
    /// Phone & Camera: how loud the phone's sound goes into the video (0…1), so app sounds
    /// don't drown out the voice. It's the phone scene's volume, changeable there afterwards.
    var phoneVolume: Double = UserDefaults.app.object(forKey: "RecorderPhoneVolume") as? Double ?? Recorder.standardPhoneVolume {
        didSet { UserDefaults.app.set(phoneVolume, forKey: "RecorderPhoneVolume") }
    }
    /// Phone & Camera: play the phone's sound on the Mac while previewing and recording (the
    /// phone itself goes silent). Headphones keep the microphone from hearing it too.
    var hearPhone: Bool = UserDefaults.app.object(forKey: "RecorderHearPhone") as? Bool ?? true {
        didSet {
            UserDefaults.app.set(hearPhone, forKey: "RecorderHearPhone")
            phoneCapture?.hearVolume = hearPhone ? 1 : 0
        }
    }
    /// Half: app sounds (Duolingo's dings) came in far louder than the voice at full level.
    static let standardPhoneVolume = 0.5
    /// The phone's level as it will be in the video (the meter shows this).
    var phoneLevelInVideo: Float {
        phoneVolume <= 0 ? -120 : phoneLevel + Float(20 * log10(phoneVolume))
    }

    /// How late each camera's pictures arrive (seconds, by camera ID), measured with a clap:
    /// an iPhone over Continuity Camera is a few hundred milliseconds behind a USB microphone.
    private(set) var pictureDelays: [String: Double] =
        UserDefaults.app.dictionary(forKey: "RecorderPictureDelays") as? [String: Double] ?? [:]

    /// The chosen camera's delay; recordings from it have their pictures moved this much earlier.
    var pictureDelay: Double {
        get { cameraID.flatMap { pictureDelays[$0] } ?? 0 }
        set {
            guard let cameraID else { return }
            pictureDelays[cameraID] = (newValue * 100).rounded() / 100
            UserDefaults.app.set(pictureDelays, forKey: "RecorderPictureDelays")
            capture?.pictureDelay = mode.usesCamera ? pictureDelay : 0
        }
    }

    /// The chosen camera hasn't had its clap check while the sound comes from another device
    /// (e.g. a DJI Osmo Pocket over USB with a RØDE microphone): its pictures are timed when
    /// they reach the Mac, after the camera has processed them, so lips trail the words.
    var needsSyncCheck: Bool {
        guard mode.usesCamera, let cameraID, let micID, pictureDelays[cameraID] == nil else { return false }
        let camera = devices.cameras.first { $0.id == cameraID }?.name ?? ""
        let mic = devices.microphones.first { $0.id == micID }?.name ?? ""
        return !Self.sameDevice(camera: camera, microphone: mic)
    }

    /// A camera and microphone that are one device ("Sam's iPhone Camera" and "Sam's iPhone
    /// Microphone"), whose picture and sound arrive together.
    static func sameDevice(camera: String, microphone: String) -> Bool {
        func base(_ name: String) -> String {
            var n = name
            for suffix in [" Camera", " Microphone", " Mic", " UVC"] where n.hasSuffix(suffix) { n.removeLast(suffix.count) }
            return n.trimmingCharacters(in: .whitespaces).lowercased()
        }
        let c = base(camera), m = base(microphone)
        return !c.isEmpty && c == m
    }

    enum SyncCheckState: Equatable { case idle, listening, done(String), failed(String) }
    /// The clap check: listening, or what it found.
    private(set) var syncCheck: SyncCheckState = .idle

    /// Voice only: the footage's sound under the voiceover.
    var footageSound: FootageSound = FootageSound(rawValue: UserDefaults.app.string(forKey: "RecorderFootageSound") ?? "") ?? .lower {
        didSet { UserDefaults.app.set(footageSound.rawValue, forKey: "RecorderFootageSound") }
    }
    /// Voice only: hear the video while recording (needs headphones, or the microphone picks
    /// it up). Off: it plays silently, so you can still watch it to time your words.
    var hearVideo: Bool = UserDefaults.app.bool(forKey: "RecorderHearVideo") {
        didSet { UserDefaults.app.set(hearVideo, forKey: "RecorderHearVideo") }
    }
    /// The video is playing along with the take (recording over playback, or a voiceover).
    @ObservationIgnored private var playingAlong = false
    /// This take is a camera layer with the video playing along: it stops when the video ends.
    @ObservationIgnored private var layerAlong = false

    /// Camera ▸ As a layer: the video plays from the playhead while you record, so you can
    /// comment on it as it goes (silent unless `hearVideo`).
    var playsVideoAlong: Bool {
        Self.playsVideoAlong(mode: mode, placement: placement, overPlayback: overPlayback != nil,
                             videoIsEmpty: session?.video.spine.isEmpty ?? true)
    }
    nonisolated static func playsVideoAlong(mode: Mode, placement: RecordingPlacement, overPlayback: Bool,
                                            videoIsEmpty: Bool) -> Bool {
        !overPlayback && mode == .camera && placement == .layer && !videoIsEmpty
    }

    /// The recorder's picture shows the playing video with the camera as a bubble on it (from
    /// the countdown on; before that the camera fills it, for framing yourself).
    var showsVideoUnderCamera: Bool {
        guard playsVideoAlong else { return false }
        switch phase {
        case .countdown, .recording, .paused, .finishing: return true
        default: return false
        }
    }

    /// Hide the editor while recording the screen (REC-008).
    var hideWindow: Bool = UserDefaults.app.object(forKey: "RecorderHideWindow") as? Bool ?? true {
        didSet { UserDefaults.app.set(hideWindow, forKey: "RecorderHideWindow") }
    }

    /// The live camera (for the preview) and the screen capture.
    private(set) var capture: CameraCapture?
    /// Phone & Camera: the phone's screen and sound (its own session, apart from the camera's).
    private(set) var phoneCapture: CameraCapture?
    @ObservationIgnored private var screen: ScreenCapture?
    @ObservationIgnored private var soundCapture: ComputerSoundCapture?
    /// The computer's sound for the take being recorded (kept apart from `writers`: a take
    /// with a silent computer is still a take).
    @ObservationIgnored private var soundWriter: RecordingWriter?
    /// The files of the take being recorded: the main one (camera, or screen) and, with Screen &
    /// Camera, the camera's.
    @ObservationIgnored private var writers: [RecordingWriter] = []
    @ObservationIgnored private var testSources: [TestPatternSource] = []
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private weak var session: EditorSession?
    @ObservationIgnored private var startTime: Double = 0
    @ObservationIgnored private var restarting = false
    @ObservationIgnored private var hiddenWindows: [NSWindow] = []
    @ObservationIgnored private var floating: FloatingRecordControl?
    @ObservationIgnored private var hotKey: GlobalHotKey?

    /// Below this, a warning; below the second, recording stops by itself (REC-009).
    static let lowDisk: Int64 = 2_000_000_000, criticalDisk: Int64 = 300_000_000

    init() {
        cameraID = UserDefaults.app.string(forKey: "RecorderCamera")
        micID = UserDefaults.app.string(forKey: "RecorderMic")
        phoneID = UserDefaults.app.string(forKey: "RecorderPhone")
        displayID = (UserDefaults.app.object(forKey: "RecorderDisplay") as? Int).map { CGDirectDisplayID($0) }
    }

    var isRecording: Bool { phase == .recording || phase == .paused || phase == .finishing }

    // MARK: Opening and closing

    /// Opens the recorder: asks for the permissions the mode needs, picks devices (the
    /// remembered ones, else an iPhone camera if there is one) and starts the preview.
    func open(for session: EditorSession) async {
        // Never while a take is running: starting the preview again would leave the take's
        // file recording in the background (2026-12-13: Take 2 ran on for 24 minutes).
        if isRecording { return }
        if case .countdown = phase { return }
        self.session = session
        problem = nil
        guard session.packageURL != nil else { problem = "Open or create a project to record into."; return }
        prompter.recorderOpened(package: session.packageURL)
        if overPlayback != nil, mode != .screenOnly { mode = .screenOnly }
        devices.refresh()
        if mode.usesCamera, !(await Self.allowed(.video)) {
            problem = "Sharpee isn't allowed to use the camera. Turn it on in System Settings ▸ Privacy & Security ▸ Camera."
            return
        }
        if (overPlayback == nil || overPlaybackMic) && (micID != nil || mode.usesCamera || mode == .voice), !(await Self.allowed(.audio)) {
            problem = "Sharpee isn't allowed to use the microphone. Turn it on in System Settings ▸ Privacy & Security ▸ Microphone."
            return
        }
        if mode.usesScreen || computerSound {
            guard ScreenCapture.allowed() else {
                problem = "Sharpee isn't allowed to record the screen. Turn it on in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording, then reopen the recorder."
                return
            }
            if mode.usesScreen {
                displays = (try? await ScreenCapture.displays()) ?? []
                await refreshAppsAndWindows()
                // A remembered window that's been closed (window numbers don't survive a restart): the display.
                if let chosen = appOrWindow, !(apps + windows).contains(where: { $0.target == chosen }) {
                    restarting = true; appOrWindow = nil; restarting = false
                }
            }
        }
        restarting = true
        if mode.usesCamera, cameraID == nil || !devices.cameras.contains(where: { $0.id == cameraID }) {
            let iPhone = CaptureDevices.cameraDevices().first { $0.deviceType == .continuityCamera }
            cameraID = (iPhone ?? CaptureDevices.cameraDevices().first)?.uniqueID
        }
        if mode == .phoneAndCamera, phoneID == nil || !devices.phones.contains(where: { $0.id == phoneID }) {
            phoneID = devices.phones.first?.id
        }
        if mode == .voice, devices.microphones.isEmpty {
            restarting = false
            problem = "No microphone found."
            return
        }
        if micID == nil || !devices.microphones.contains(where: { $0.id == micID }) {
            micID = AVCaptureDevice.default(for: .audio)?.uniqueID ?? devices.microphones.first?.id
        }
        if mode.usesScreen, displayID == nil || !displays.contains(where: { $0.id == displayID }) {
            displayID = displays.first { $0.id == CGMainDisplayID() }?.id ?? displays.first?.id
        }
        restarting = false
        phase = .previewing
        await startPreview()
        hotKey = GlobalHotKey { [weak self] in self?.hotKeyPressed() }
        // A phone plugged in (or out) while the recorder is open: use it straight away.
        devices.onChange = { [weak self] in self?.devicesChanged() }
        checkDisk()
    }

    /// Phone & Camera: picks up a phone that's just been plugged in, or notices it's gone.
    private func devicesChanged() {
        guard mode == .phoneAndCamera, phase == .previewing else { return }
        if let phoneID, devices.phones.contains(where: { $0.id == phoneID }) {
            if phoneCapture == nil { Task { await startPreview() } }
        } else if let first = devices.phones.first {
            restarting = true; phoneID = first.id; restarting = false
            phoneCapture?.stop(); phoneCapture = nil
            Task { await startPreview() }
        } else {
            phoneCapture?.stop(); phoneCapture = nil
            Task { await startPreview() }            // says to plug it in
        }
    }

    /// What to do when no phone shows up.
    static let noPhone = "Plug your iPhone into this Mac with a cable and unlock it (tap Trust if it asks). It shows up here a few seconds later."


    /// Closes the recorder (not while recording).
    func close() {
        guard !isRecording else { return }
        ticker?.invalidate(); ticker = nil
        capture?.stop(); capture = nil
        phoneCapture?.stop(); phoneCapture = nil
        devices.onChange = nil
        overPlayback = nil
        let screen = self.screen, sound = soundCapture
        Task { await screen?.stop(); await sound?.stop() }
        self.screen = nil
        soundCapture = nil
        hotKey = nil
        phase = .idle
        prompter.recorderClosed()
    }

    private func reopen() {
        guard phase == .previewing, let session else { return }
        close()
        Task { await open(for: session) }
    }

    private static func allowed(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)   // macOS asks once
        default: return false
        }
    }

    private func startPreview() async {
        guard phase == .previewing else { return }
        do {
            // The camera and/or microphone (screen only with a microphone: just the microphone).
            let cam = mode.usesCamera ? cameraID : nil
            let mic = overPlayback != nil && !overPlaybackMic ? nil : micID
            if cam == nil, mic == nil { capture?.stop(); capture = nil }
            if cam != nil || mic != nil {
                let capture = self.capture ?? CameraCapture()
                self.capture = capture   // before waiting, so a second start uses the same one
                try await capture.start(camera: cam, microphone: mic)
                // Closed while it was starting: turn it off again.
                guard phase == .previewing, self.capture === capture else {
                    if self.capture !== capture { capture.stop() }
                    return
                }
                capture.pictureDelay = cam == nil ? 0 : pictureDelay
                let listener = prompter.audioSink
                if mic != nil {
                    capture.onAudio = { sample in listener.append(sample) }
                } else {
                    capture.onAudio = nil
                }
            }
            prompter.hasMicrophone = mic != nil
            if mode == .phoneAndCamera {
                guard let phoneID, devices.phones.contains(where: { $0.id == phoneID }) else {
                    phoneCapture?.stop(); phoneCapture = nil
                    problem = Self.noPhone
                    startTicker()
                    return
                }
                if phoneCapture == nil {
                    let phone = CameraCapture()
                    phone.hearVolume = hearPhone ? 1 : 0          // heard on the Mac (the phone goes quiet)
                    phoneCapture = phone
                    // The phone is both "camera" and "microphone": its screen and its sound.
                    try await phone.start(camera: phoneID, microphone: phoneID)
                    guard phase == .previewing, phoneCapture === phone else {
                        if phoneCapture !== phone { phone.stop() }
                        return
                    }
                }
            } else if let phone = phoneCapture {
                phone.stop(); phoneCapture = nil
            }
            if mode.usesScreen, let target = screenTarget, screen == nil {
                let screen = ScreenCapture()
                try await screen.start(target)
                self.screen = screen
            }
            if computerSound, soundCapture == nil {
                let sound = ComputerSoundCapture()
                try await sound.start(display: displayID)
                soundCapture = sound
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        startTicker()
    }

    private func restartPreview() {
        guard !restarting, phase == .previewing else { return }
        if mode.usesScreen {           // another display: start the screen capture again
            let old = screen
            screen = nil
            Task { await old?.stop(); await startPreview() }
        } else {
            Task { await startPreview() }
        }
    }

    // MARK: Recording

    var canRecord: Bool {
        phase == .previewing && problem == nil && syncCheck != .listening
            && (mode.usesScreen ? screen != nil : capture != nil) && (mode != .phoneAndCamera || phoneCapture != nil)
    }

    /// Record (⌘⇧R): 3-2-1, then records.
    func record() {
        guard canRecord, let session, session.packageURL != nil else { return }
        // At once, not in the task: a second press (the shortcut and the button together)
        // then finds the countdown running and does nothing.
        phase = .countdown(3)
        startTime = session.playhead
        if prompter.atEnd { prompter.backToStart() }      // read through last time: from the top
        Task {
            for n in [3, 2, 1] {
                phase = .countdown(n)
                try? await Task.sleep(for: .seconds(1))
                guard case .countdown = phase else { return }       // cancelled
            }
            begin()
        }
    }

    /// Starts writing the take: one file per track, all starting at this moment.
    private func begin() {
        guard let base = newTakeName() else { phase = .previewing; return }
        // A take still open (shouldn't happen) is finished first, so it can't keep recording.
        let leftovers = writers
        if !leftovers.isEmpty { Task { for writer in leftovers { _ = await writer.finish() } } }
        var now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if let over = overPlayback, let session {
            // The take and the playback start at the same instant, a moment from now (time to
            // seek), so the recording lines up exactly with what's heard (REC-010).
            now += 0.4
            playbackHostStart = now
            syncLog = []
            let start = now
            playingAlong = true
            session.playback?.holdsRebuilds = true
            Task { await session.playback?.play(from: over.start, atHostTime: start) }
        } else if mode == .voice || playsVideoAlong, let session, let playback = session.playback, startTime < session.duration - 0.1 {
            // A voiceover, or a camera layer: the video plays from the playhead as you talk
            // (silently unless asked: the microphone would hear the speakers), starting with the take.
            now += 0.4
            playbackHostStart = now
            let start = now, from = startTime
            syncLog = []
            playback.player.isMuted = !hearVideo
            playingAlong = true
            playback.holdsRebuilds = true
            layerAlong = mode == .camera
            Task { await playback.play(from: from, atHostTime: start) }
        }
        writers = []
        switch mode {
        case .camera:
            // (With the computer's sound or the video playing along, the file starts with them.)
            let writer = RecordingWriter(url: base.appending(""), expectsAudio: micID != nil || !testSources.isEmpty,
                                         sharedStart: computerSound || layerAlong ? now : nil)
            writers = [writer]
            capture?.writer = writer
        case .screenAndCamera:
            let screenFile = RecordingWriter(url: base.appending(" screen"), expectsAudio: false, sharedStart: now)
            let cameraFile = RecordingWriter(url: base.appending(" camera"), expectsAudio: micID != nil || !testSources.isEmpty, sharedStart: now)
            writers = [screenFile, cameraFile]
            screen?.writer = screenFile
            capture?.writer = cameraFile
        case .phoneAndCamera:
            // The phone's screen with its sound (the app's), and the camera with the microphone.
            let phoneFile = RecordingWriter(url: base.appending(" phone"), expectsAudio: true, sharedStart: now)
            let cameraFile = RecordingWriter(url: base.appending(" camera"), expectsAudio: micID != nil || !testSources.isEmpty, sharedStart: now)
            writers = [phoneFile, cameraFile]
            phoneCapture?.writer = phoneFile
            capture?.writer = cameraFile
        case .screenOnly:
            let withMic = overPlayback == nil ? micID != nil : (overPlaybackMic && micID != nil)
            let writer = RecordingWriter(url: base.appending(""), expectsAudio: withMic || testSources.count > 1, sharedStart: now)
            writers = [writer]
            screen?.writer = writer
            capture?.writer = writer          // just the microphone's sound
        case .voice:
            // A sound file, starting exactly with the playback.
            let writer = RecordingWriter(url: base.url(" voice", ext: "m4a"), expectsAudio: true, sharedStart: now, audioOnly: true)
            writers = [writer]
            capture?.writer = writer
        }
        if computerSound {
            soundWriter = RecordingWriter(url: base.url(" computer sound", ext: "m4a"), expectsAudio: true,
                                          sharedStart: now, audioOnly: true)
            soundCapture?.writer = soundWriter
        }
        // Test pattern instead of devices: the first is the screen (or camera), the second the camera.
        for (source, writer) in zip(testSources, writers + writers) { source.writer = writer }
        elapsed = 0
        phase = .recording
        if mode.usesScreen && hideWindow { hideEditor() }
    }

    /// "Check sync with a clap": listens for 4 seconds while you clap once in front of the
    /// camera, then measures how late its pictures arrive and remembers it for this camera.
    func checkSync() {
        guard phase == .previewing, mode.usesCamera, let capture, micID != nil, syncCheck != .listening else { return }
        syncCheck = .listening
        capture.beginSyncCheck()
        Task {
            try? await Task.sleep(for: .seconds(4))
            do {
                let delay = try await capture.endSyncCheck()
                guard delay > -0.25, delay < 1.5 else {
                    syncCheck = .failed("That didn't look right (\(String(format: "%.2f", delay)) s). Try again: one sharp clap, hands in the picture.")
                    return
                }
                pictureDelay = max(0, delay)
                let name = devices.cameras.first { $0.id == cameraID }?.name ?? "this camera"
                syncCheck = .done(pictureDelay < 0.02
                    ? "The picture and sound are in sync with \(name)."
                    : "The picture arrives \(String(format: "%.2f", pictureDelay)) s late: corrected for every recording with \(name).")
            } catch SyncCheck.Failure.noClapHeard {
                syncCheck = .failed("No clap heard. Clap once, sharply, near the microphone.")
            } catch {
                syncCheck = .failed("No clap seen. Clap with your hands in the picture.")
            }
        }
    }

    func cancelCountdown() { if case .countdown = phase { phase = .previewing } }

    func pauseOrResume() {
        var now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if phase == .recording {
            writers.forEach { $0.pause(at: now) }
            soundWriter?.pause(at: now)
            if playingAlong { session?.playback?.pause() }               // the scene pauses too
            phase = .paused
        } else if phase == .paused {
            if playingAlong {
                now += 0.15                                               // both carry on together
                session?.playback?.resume(atHostTime: now)
            }
            writers.forEach { $0.resume(at: now) }
            soundWriter?.resume(at: now)
            phase = .recording
        }
    }

    /// Stops, finishes the files and places the take (one undo step); transcription follows.
    func stop() async {
        guard phase == .recording || phase == .paused, !writers.isEmpty else { return }
        phase = .finishing
        if playingAlong { session?.playback?.pause() }
        playingAlong = false
        layerAlong = false
        session?.playback?.holdsRebuilds = false
        session?.playback?.player.isMuted = false
        capture?.writer = nil
        phoneCapture?.writer = nil
        screen?.writer = nil
        soundCapture?.writer = nil
        testSources.forEach { $0.stop() }
        var finished: [URL] = []
        for writer in writers where await writer.finish() { finished.append(writer.url) }
        // The computer's sound (none if nothing played a sound the whole time).
        var computerSoundFile: URL?
        if let soundWriter, await soundWriter.finish() { computerSoundFile = soundWriter.url }
        soundWriter = nil
        let wrote = writers
        writers = []
        showEditor()
        // The camera's file: did any picture go missing? (Not the screen's: a screen only
        // sends a picture when something on it changes, so holes there are normal.)
        let cameraFile: RecordingWriter? = switch mode {
        case .camera: wrote.first
        case .screenAndCamera, .phoneAndCamera: wrote.count > 1 ? wrote[1] : nil
        default: nil
        }
        if let cameraFile, finished.contains(cameraFile.url),
           let notice = Self.missingPictureNotice(cameraFile.pictureReport, take: cameraFile.url.deletingPathExtension().lastPathComponent) {
            session?.notice = notice
        }
        // Recorded on the Mac for a project on a drive: the files go into the project now.
        if let recordings = session?.recordingsFolder, let first = finished.first ?? computerSoundFile,
           first.deletingLastPathComponent().standardizedFileURL.path != recordings.standardizedFileURL.path {
            do {
                let moved = try await RecordingStaging.moveIntoProject(finished + [computerSoundFile].compactMap { $0 }, recordings: recordings)
                finished = Array(moved.prefix(finished.count))
                if computerSoundFile != nil { computerSoundFile = moved.last }
            } catch {
                problem = "The take is saved on this Mac, but couldn't be moved into the project: \(error.localizedDescription)"
                phase = testSources.isEmpty ? .previewing : .idle
                testSources = []
                return
            }
        }
        if let session, finished.count == wrote.count, mode == .voice, overPlayback == nil, let url = finished.first {
            await session.placeVoiceover(url, at: startTime, footage: footageSound.volume)
        } else if let session, finished.count == wrote.count, let over = overPlayback, let url = finished.first {
            await session.placeOverPlayback(url, start: over.start, withSound: overPlaybackMic && micID != nil,
                                            computerSound: computerSoundFile)
        } else if let session, finished.count == wrote.count {
            await session.placeTake(finished, mode: mode, placement: placement, sound: sound, at: startTime,
                                    computerSound: computerSoundFile, phoneVolume: phoneVolume)
        } else {
            problem = wrote.compactMap(\.failure).first?.localizedDescription
                ?? (mode == .voice ? "Nothing was recorded (no sound arrived from the microphone)." : "Nothing was recorded (no picture arrived).")
        }
        phase = testSources.isEmpty ? .previewing : .idle
        testSources = []
    }

    /// The warning after a take whose camera picture has holes (nil when it's whole, or the
    /// holes add up to less than a third of a second).
    nonisolated static func missingPictureNotice(_ report: RecordingWriter.PictureReport, take: String) -> (title: String, text: String)? {
        guard report.missing >= 0.3 else { return nil }
        let seconds = String(format: "%.1f", report.missing)
        let places = report.gaps == 1 ? "one place" : "\(report.gaps) places"
        var why: [String] = []
        if report.writerDropped > 0 {
            why.append("\(report.writerDropped) pictures were dropped because the Mac fell behind saving them "
                       + "(usually when it's short of memory or busy with other apps: quitting big apps such as Docker helps).")
        }
        if report.cameraDropped > 0 {
            why.append("The camera dropped \(report.cameraDropped) pictures itself.")
        }
        if why.isEmpty {
            why.append("The camera sent no picture for a moment (its cable, a USB hub or the camera itself).")
        }
        // The cable advice only when the camera's side lost pictures, not when the Mac did.
        let fromCamera = report.cameraDropped > 0 || report.writerDropped == 0
        let cable = fromCamera ? " Plugging the camera straight into the Mac (not through a hub or a monitor) usually helps." : ""
        return ("\(take) is missing \(seconds) s of picture",
                "In \(places) the picture holds still while the sound carries on. " + why.joined(separator: " ") + cable)
    }

    /// "recordings/Take 3" in the open project (".mov" and " screen"/" camera" added per file).
    /// A project that isn't on this Mac (an external drive) records into a folder on the Mac
    /// instead; the files move into the project when the take stops (RecordingStaging).
    private func newTakeName() -> TakeName? {
        guard let session, let package = session.packageURL else { return nil }
        let recordings = package.appending(path: "recordings")
        let staging = RecordingStaging.isOnComputer(package) ? nil
            : RecordingStaging.folder(for: session.project.id, computerFolder: AppState.projectsFolder)
        let folder = staging ?? recordings
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let taken = [recordings, folder].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        var n = 1
        while taken.contains(where: { $0.hasPrefix("Take \(n).") || $0.hasPrefix("Take \(n) ") }) { n += 1 }
        return TakeName(folder: folder, name: "Take \(n)")
    }

    struct TakeName {
        let folder: URL, name: String
        func appending(_ suffix: String) -> URL { url(suffix, ext: "mov") }
        func url(_ suffix: String, ext: String) -> URL { folder.appending(path: name + suffix + "." + ext) }
    }

    // MARK: Hiding the editor while recording the screen

    private func hideEditor() {
        hiddenWindows = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
        hiddenWindows.forEach { $0.orderOut(nil) }
        floating = FloatingRecordControl(recorder: self)
        floating?.show()
    }

    private func showEditor() {
        floating?.close()
        floating = nil
        hiddenWindows.forEach { $0.makeKeyAndOrderFront(nil) }
        hiddenWindows = []
        NSApp.activate()
    }

    /// ⌘⇧R anywhere (even with the editor hidden): record, or stop.
    private func hotKeyPressed() {
        switch phase {
        case .previewing: record()
        case .recording, .paused: Task { await stop() }
        case .countdown: cancelCountdown()
        default: break
        }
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
        prompter.tick(seconds: 0.1, recording: phase == .recording)
        computerLevel = soundCapture?.level ?? -120
        phoneLevel = mode == .phoneAndCamera ? (phoneCapture?.level ?? -120) : -120
        let host = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if let writer = writers.first { elapsed = writer.recorded(at: host) }
        // Recording over playback: stop at the end of the selection (or of the video).
        if let over = overPlayback, phase == .recording, host > playbackHostStart + 0.5, let session {
            if let player = session.playback { syncLog.append((player.currentSeconds, host)) }
            if let end = over.end, session.playhead >= end - 0.03 { Task { await stop() } }
            else if session.playback?.isPlaying == false { Task { await stop() } }
        }
        if layerAlong, playingAlong, phase == .recording, let player = session?.playback { syncLog.append((player.currentSeconds, host)) }
        // A camera layer recorded along to the video: stop when the video ends.
        if layerAlong, playingAlong, phase == .recording, host > playbackHostStart + 0.5, session?.playback?.isPlaying == false {
            Task { await stop() }
        }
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

    // MARK: Testing without devices

    /// `-testRecordFake "3,2,3"` (with `-RecorderMode`): records test patterns instead of the
    /// screen, camera and microphone for 3 s, pauses 2 s, records 3 s more, stops and places it.
    func testRecord(_ steps: [Double], session: EditorSession) async {
        self.session = session
        startTime = session.playhead
        switch mode {
        case .camera: testSources = [TestPatternSource()]
        case .screenAndCamera: testSources = [TestPatternSource(width: 2880, height: 1800, withSound: false), TestPatternSource()]
        case .phoneAndCamera: testSources = [TestPatternSource(width: 886, height: 1920, withSound: true), TestPatternSource()]
        case .screenOnly:
            // -testScreenSize 1000x1600: a pretend window instead of a display.
            let size = (UserDefaults.app.string(forKey: "testScreenSize") ?? "2880x1800").split(separator: "x").compactMap { Int($0) }
            testSources = [TestPatternSource(width: size.first ?? 2880, height: size.last ?? 1800, withSound: true)]
        case .voice:
            // A tone for the microphone (its pictures are ignored by the sound-only file).
            testSources = [TestPatternSource(width: 16, height: 16, withSound: true)]
        }
        let wasHide = hideWindow
        hideWindow = false
        testSources.forEach { $0.start() }
        begin()
        // The computer's sound: a third test tone, feeding the sound file only.
        if computerSound, let soundWriter {
            let tone = TestPatternSource(width: 16, height: 16, withSound: true)
            tone.writer = soundWriter
            tone.start()
            testSources.append(tone)
        }
        hideWindow = wasHide
        startTicker()
        for (i, seconds) in steps.enumerated() {
            if i > 0 { pauseOrResume() }
            // (Ends early if the recording stops by itself, e.g. at the end of the selection.)
            for _ in 0..<Int(seconds * 10) where phase == .recording || phase == .paused {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if phase == .paused { pauseOrResume() }
        await stop()
    }
}

extension EditorSession {
    /// Adds a finished take (its files) to the project and puts it into the video (REC-002…006).
    /// With `computerSound`, the computer's sound file goes on its own layer over the take.
    func placeTake(_ files: [URL], mode: Recorder.Mode, placement: RecordingPlacement, sound: RecordingSound, at time: Double,
                   computerSound: URL? = nil, phoneVolume: Double = 1) async {
        guard let packageURL else { return }
        do {
            if let first = files.first, let folder = recordingsFolder {
                TakeList.remember(mode, take: TakeList.takeName(of: first), in: folder)
            }
            var sources: [SourceMedia] = []
            for (i, url) in files.enumerated() {
                // A take put back from the Takes list may still be in the project (e.g. used in
                // another video): the same source, so its transcript isn't made twice.
                if let known = source(recordedAt: url) { sources.append(known); continue }
                var source = try await MediaFiles.probe(url)
                // It lives inside the project (recordings/…), not referenced from elsewhere.
                let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
                source.location = .recorded(relativePath: relative)
                source.name = TakeList.displayName(of: url)   // "Take 3 camera", or the take's new name
                // The Mac's screen or the phone's: shown whole when it's a very different shape.
                if (mode.usesScreen || mode == .phoneAndCamera) && i == 0 { source.kind = .screen }
                sources.append(source)
            }
            var ops: [EditOperation]
            if mode == .phoneAndCamera, sources.count == 2 {
                ops = Recordings.placePhoneAndCamera(phone: sources[0], camera: sources[1], placement: placement,
                                                     sound: sound, at: time, video: videoID, project: project,
                                                     layout: CameraLayoutLibrary.phoneLayout, phoneVolume: phoneVolume)
            } else if mode == .screenAndCamera, sources.count == 2 {
                ops = Recordings.placeScreenAndCamera(screen: sources[0], camera: sources[1], placement: placement,
                                                      sound: sound, at: time, video: videoID, project: project,
                                                      layout: CameraLayoutLibrary.defaultLayout)
            } else if let take = sources.first {
                ops = Recordings.placeOperations(take, placement: placement, sound: sound, at: time, video: videoID, project: project,
                                                 layout: CameraLayoutLibrary.defaultLayout)
            } else { return }
            ops += try await computerSoundOperations(computerSound, at: time, take: sources.first?.id, after: ops)
            let name = sources.first.map { $0.name.replacingOccurrences(of: " screen", with: "").replacingOccurrences(of: " phone", with: "") } ?? "Take"
            perform(ops, label: "Record \"\(name)\"")
            seek(to: time + 0.01)
        } catch {
            lastError = "The recording was saved (in the project's recordings folder) but couldn't be added: \(error.localizedDescription)"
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

extension EditorSession {
    /// Puts a voiceover (Voice only) on a "Voiceover" layer at `time`, turning the footage
    /// down to `footage` under it (nil = leave it). One undo step; it's attached to the words
    /// there, so it moves with them when earlier parts are cut.
    func placeVoiceover(_ url: URL, at time: Double, footage: Double?) async {
        guard let packageURL else { return }
        do {
            TakeList.remember(.voice, take: TakeList.takeName(of: url), in: packageURL.appending(path: "recordings"))
            var source: SourceMedia
            if let known = self.source(recordedAt: url) { source = known } else {
                source = try await MediaFiles.probe(url)
                let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
                source.location = .recorded(relativePath: relative)
                source.name = TakeList.displayName(of: url)   // "Take 3 camera", or the take's new name
                source.kind = .audio
            }
            var ops = Recordings.voiceoverOperations(source, at: time, footageVolume: footage, video: videoID, project: project)
            // With the video's own sound muted, its words aren't heard: the transcript shows the
            // voiceover's words instead (the transcript header's "Words from" switches back).
            if footage == 0, video.transcriptLayer == nil,
               let layer = ops.lazy.compactMap({ op -> LayerID? in if case .insertItem(_, let l, _) = op { l } else { nil } }).first {
                ops.append(.setTranscriptLayer(videoID, layer))
            }
            perform(ops, label: "Record voiceover")
            seek(to: time + 0.01)
        } catch {
            lastError = "The voiceover was saved (in the project's recordings folder) but couldn't be added: \(error.localizedDescription)"
        }
    }
}

extension EditorSession {
    /// On opening a project: a take's camera or computer sound that drifted away from its take
    /// (recorded before they were locked together) goes back with it. One undo step.
    func reattachTakeCompanions() {
        giveScreenTakesTheirWords()
        rescueStrandedTake()
        let ops = Recordings.reattachOperations(project: project)
        guard !ops.isEmpty else { return }
        perform(ops, label: "Put takes' camera and computer sound back with their takes")
        notice = ("Fixed \(ops.count) recording\(ops.count == 1 ? "" : "s") that had moved away from \(ops.count == 1 ? "its take" : "their takes")",
                  "A take's camera (with your microphone) or computer sound had been attached to the scene before it, so it moved when that scene moved. It's back with its take, and now stays with it. Edit ▸ Undo puts it back as it was.")
    }

    /// A take recorded "As a layer" into a video with no scenes ended up as a muted bubble over
    /// an empty timeline (fixed since; see `Recordings.effective`). On opening, it goes into the
    /// scene. One undo step.
    func rescueStrandedTake() {
        let ops = Recordings.strandedTakeOperations(project: project)
        guard !ops.isEmpty else { return }
        perform(ops, label: "Put the recording into the video")
        notice = ("Your recording is now in the video",
                  "It had been added as a small layer over an empty video, so the timeline looked empty. It's now the video itself, with its sound. Edit ▸ Undo puts it back as it was.")
    }

    /// "Unlock from Speech": the screen share becomes an ordinary layer where it is now.
    func unlockFromSpeech(_ item: Item) {
        updateItem(Recordings.unlocked(item, resolved: resolved), label: "Unlock from speech")
    }
}


extension EditorSession {
    /// Record ▸ Screen over This… / transcript ▸ Record Screen over This (REC-010): opens the
    /// recorder to record the screen while the video plays from the selected words (to their
    /// end) or from the playhead.
    func recordScreenOverSelection() {
        let range = selectedTimeRange
        recorder.overPlayback = Recorder.OverPlayback(start: range?.start ?? playhead, end: range?.end)
        recorder.mode = .screenOnly
        recorderShown = true
    }

    /// Puts a screen share recorded along to playback over the video, locked to the speech.
    func placeOverPlayback(_ url: URL, start: Double, withSound: Bool, computerSound: URL? = nil) async {
        guard let packageURL else { return }
        do {
            var source = try await MediaFiles.probe(url)
            let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
            source.location = .recorded(relativePath: relative)
            source.name = url.deletingPathExtension().lastPathComponent
            source.kind = .screen
            var ops = Recordings.placeOverPlayback(source, start: start, withSound: withSound, video: videoID, project: project)
            ops += try await computerSoundOperations(computerSound, at: start, take: source.id, after: ops)
            perform(ops, label: "Record screen over \(Timecode.string(start, decimals: 1))")
            seek(to: start + 0.01)
        } catch {
            lastError = "The screen recording was saved (in the project's recordings folder) but couldn't be added: \(error.localizedDescription)"
        }
    }
}

extension EditorSession {
    /// The edit that adds a take's computer-sound file at `time`, in the video as it will be
    /// after `ops` (the take going in). None without a file.
    fileprivate func computerSoundOperations(_ url: URL?, at time: Double, take: SourceID?,
                                             after ops: [EditOperation]) async throws -> [EditOperation] {
        guard let url, let packageURL else { return [] }
        var source: SourceMedia
        if let known = self.source(recordedAt: url) { source = known } else {
            source = try await MediaFiles.probe(url)
            let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
            source.location = .recorded(relativePath: relative)
            source.name = url.deletingPathExtension().lastPathComponent
            source.kind = .audio
        }
        var after = project
        for op in ops { try after.apply(op) }
        return Recordings.computerSoundOperations(source, at: time, take: take, video: videoID, project: after)
    }
}
