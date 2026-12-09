import AppKit
import AVFoundation
import NaturalLanguage
import Observation
import Speech
import EditorCore

/// The teleprompter (REC-011): a script shown large in a window near the camera while you
/// record. It follows your voice (on-device speech recognition matches what you say to the
/// script) or scrolls at a steady pace. The script is kept with the project, in `script.txt`
/// in its package (a note for recording, not part of the edit, so not an undoable operation).
/// Its window is left out of every screen recording.
@MainActor
@Observable
final class Teleprompter {
    enum Pace: String, CaseIterable {
        case voice, steady
        var name: String { self == .voice ? "Follow my voice" : "Scroll steadily" }
    }

    /// The script as typed.
    private(set) var text = ""
    /// The script in words and pieces (sentences), for showing and following.
    private(set) var script = PrompterScript("")
    /// Where the reader is: the number of the next word to say (fractional while scrolling steadily).
    var position: Double = 0

    var pace = Pace(rawValue: UserDefaults.app.string(forKey: "PrompterPace") ?? "") ?? .voice {
        didSet { UserDefaults.app.set(pace.rawValue, forKey: "PrompterPace"); updateListening() }
    }
    /// Scroll steadily: reading speed.
    var wordsPerMinute: Double = UserDefaults.app.object(forKey: "PrompterSpeed") as? Double ?? 140 {
        didSet { UserDefaults.app.set(wordsPerMinute, forKey: "PrompterSpeed") }
    }
    var fontSize: Double = UserDefaults.app.object(forKey: "PrompterFontSize") as? Double ?? 34 {
        didSet { UserDefaults.app.set(fontSize, forKey: "PrompterFontSize") }
    }
    /// Flipped left to right, for a teleprompter mirror in front of the camera.
    var mirrored: Bool = UserDefaults.app.bool(forKey: "PrompterMirrored") {
        didSet { UserDefaults.app.set(mirrored, forKey: "PrompterMirrored") }
    }
    /// Show it whenever the recorder is open (remembered).
    var wanted: Bool = UserDefaults.app.bool(forKey: "PrompterShown") {
        didSet { UserDefaults.app.set(wanted, forKey: "PrompterShown"); updateWindow() }
    }
    /// Typing the script rather than reading it.
    var isEditing = false
    /// What's happening with voice following ("Listening…", or why it can't).
    private(set) var listeningNote: String?
    /// Whether the microphone is on (voice following needs it).
    var hasMicrophone = true { didSet { updateListening() } }

    /// The project whose script this is.
    @ObservationIgnored private(set) var package: URL?
    /// Whether the recorder is open (the window shows only then).
    @ObservationIgnored private var recorderOpen = false
    @ObservationIgnored private var window: TeleprompterWindow?
    @ObservationIgnored private lazy var listener = SpeechListener { [weak self] words in
        Task { @MainActor in self?.heard(words) }
    }
    /// The last words heard, so the same ones aren't followed twice (after a nudge, say).
    @ObservationIgnored private var lastHeard: [String] = []

    // MARK: The script

    static func scriptURL(_ package: URL) -> URL { package.appending(path: "script.txt") }

    /// Reads the project's script (when another project is opened).
    func attach(to package: URL?) {
        guard package != self.package else { return }
        self.package = package
        let saved = package.flatMap { try? String(contentsOf: Self.scriptURL($0), encoding: .utf8) } ?? ""
        setText(saved, save: false)
        position = 0
    }

    /// Changes the script (and saves it with the project).
    func setText(_ newText: String, save: Bool = true) {
        guard newText != text || !save else { return }
        text = newText
        script = PrompterScript(newText)
        position = min(position, Double(script.words.count))
        lastHeard = []
        if save, let package { try? newText.write(to: Self.scriptURL(package), atomically: true, encoding: .utf8) }
        listener.hints = Self.hints(script)
    }

    var isEmpty: Bool { script.words.isEmpty }
    var atEnd: Bool { Int(position) >= script.words.count }

    /// The piece (sentence) being read.
    var currentChunk: Int { script.chunk(containing: Int(position)) }

    // MARK: Moving through it

    /// Back to the first word.
    func backToStart() { position = 0; lastHeard = [] }

    /// One piece on (1) or back (-1): to the start of that piece.
    func nudge(_ by: Int) {
        guard !script.chunks.isEmpty else { return }
        let target = min(max(0, currentChunk + by), script.chunks.count - 1)
        // Back from partway through a piece first goes to its own start.
        let start = script.chunks[currentChunk].lowerBound
        if by < 0, Int(position) > start { position = Double(start) } else { position = Double(script.chunks[target].lowerBound) }
    }

    /// Clicked a piece: read from there.
    func jump(toChunk index: Int) {
        guard script.chunks.indices.contains(index) else { return }
        position = Double(script.chunks[index].lowerBound)
    }

    /// Every tenth of a second from the recorder: scrolling steadily moves on while recording.
    func tick(seconds: Double, recording: Bool) {
        guard pace == .steady, recording, !isEditing, !atEnd else { return }
        position = min(Double(script.words.count), position + wordsPerMinute / 60 * seconds)
    }

    /// Words heard by speech recognition (all of the current stretch, the latest last).
    func heard(_ words: [String]) {
        guard pace == .voice, !isEditing, words != lastHeard else { return }
        lastHeard = words
        let next = ScriptFollower.position(heard: words, current: Int(position), in: script)
        if next != Int(position) { position = Double(next) }
    }

    // MARK: Recorder open and closed

    func recorderOpened(package: URL?) {
        attach(to: package)
        recorderOpen = true
        updateWindow()
    }

    func recorderClosed() {
        recorderOpen = false
        updateWindow()
    }

    /// The listener, for the camera capture to hand the microphone's samples to (on its queue).
    var audioSink: SpeechListener { listener }

    private func updateWindow() {
        let show = wanted && recorderOpen && !AppState.isRunningTests
        if show, window == nil {
            window = TeleprompterWindow(prompter: self) { [weak self] in self?.wanted = false }
            if isEmpty { isEditing = true }
        }
        if show { window?.show() } else { window?.close(); window = nil }
        updateListening()
    }

    /// Voice following runs while the window shows, scrolling by voice, with a microphone.
    private func updateListening() {
        let on = window != nil && pace == .voice && hasMicrophone
        guard on else {
            listener.stop()
            listeningNote = window != nil && pace == .voice && !hasMicrophone ? "Choose a microphone to follow your voice." : nil
            return
        }
        guard !listener.isRunning else { return }
        Task {
            guard await SpeechListener.allowed() else {
                listeningNote = "Sharpee isn't allowed to recognise speech. Turn it on in System Settings ▸ Privacy & Security ▸ Speech Recognition, or scroll steadily."
                return
            }
            guard window != nil, pace == .voice else { return }
            listeningNote = listener.start(locale: Self.locale(for: text), hints: Self.hints(script))
        }
    }

    /// The language to listen for: the script's own (e.g. Czech), else the Mac's.
    static func locale(for text: String) -> Locale {
        let supported = SFSpeechRecognizer.supportedLocales()
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue else { return .current }
        if Locale.current.language.languageCode?.identifier == language { return .current }
        return supported.first { $0.language.languageCode?.identifier == language } ?? .current
    }

    /// The script's less common words, which help speech recognition hear names and terms.
    static func hints(_ script: PrompterScript) -> [String] {
        var seen = Set<String>(), hints: [String] = []
        for word in script.words {
            let clean = word.text.trimmingCharacters(in: .punctuationCharacters)
            guard clean.count > 4, seen.insert(clean.lowercased()).inserted else { continue }
            hints.append(clean)
            if hints.count == 100 { break }
        }
        return hints
    }
}

/// Speech recognition of the microphone's sound, on the Mac itself where the language allows,
/// reporting the words heard so far. Samples arrive on the capture's queue.
nonisolated final class SpeechListener: @unchecked Sendable {
    private let lock = NSLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var startedAt = Date()
    /// Set when a stretch of recognition has ended (a long silence, an error): the next sample starts another.
    private var needsRestart = false
    /// Which stretch is current (a cancelled one still reports in, afterwards).
    private var stretchID = UUID()
    private var _hints: [String] = []
    private let onHeard: @Sendable ([String]) -> Void

    /// Recognition is restarted this often: it works in stretches, and each new one starts clean.
    static let stretch: TimeInterval = 50

    init(onHeard: @escaping @Sendable ([String]) -> Void) { self.onHeard = onHeard }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return recognizer != nil }

    /// Words to listen out for (names, terms from the script).
    var hints: [String] {
        get { lock.lock(); defer { lock.unlock() }; return _hints }
        set { lock.lock(); _hints = newValue; lock.unlock() }
    }

    static func allowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Starts listening; returns what to show ("Listening…" or a problem).
    func start(locale: Locale, hints: [String]) -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            return "Speech recognition isn't available for \(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier). Scroll steadily instead."
        }
        lock.lock()
        self.recognizer = recognizer
        _hints = hints
        startStretch()
        lock.unlock()
        return recognizer.supportsOnDeviceRecognition ? "Listening (on this Mac)…" : "Listening…"
    }

    func stop() {
        lock.lock()
        request?.endAudio(); task?.cancel()
        request = nil; task = nil; recognizer = nil
        lock.unlock()
    }

    /// A sample of the microphone's sound.
    func append(_ sample: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard recognizer != nil else { return }
        if needsRestart || Date().timeIntervalSince(startedAt) > Self.stretch { startStretch() }
        request?.appendAudioSampleBuffer(sample)
    }

    /// (With the lock held.) Ends the current stretch of recognition and starts another.
    private func startStretch() {
        request?.endAudio(); task?.cancel()
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = _hints
        // On the Mac where it can be: private, and no time limit.
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request
        startedAt = Date()
        needsRestart = false
        let id = UUID()
        stretchID = id
        let onHeard = self.onHeard
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            self.lock.lock()
            let current = self.stretchID == id
            if current, error != nil || result?.isFinal == true { self.needsRestart = true }
            self.lock.unlock()
            if current, let result { onHeard(result.bestTranscription.segments.map(\.substring)) }
        }
    }
}
