import AVFoundation
import Observation
import EditorCore

/// Plays the edited video. Owns the `AVPlayer`, rebuilds what it plays after every edit, and
/// reports the play position back to the session (which moves the transcript highlight and
/// the timeline playhead).
@MainActor
@Observable
final class PlaybackEngine {
    /// Shown by `PlayerView`.
    @ObservationIgnored let player = AVPlayer()
    private(set) var isPlaying = false
    /// Names of recordings whose files can't be found (moved, or on an unplugged drive).
    private(set) var missingFiles: [String] = []
    /// Where each opened source's file was when it was opened.
    @ObservationIgnored private var loadedFrom: [SourceID: MediaLocation] = [:]
    /// The last composition failed to build or play; shown over the preview.
    private(set) var problem: String?
    /// How loud the edit's mix is (integrated LUFS, AUD-006), measured in the background a few
    /// seconds after the last edit. nil until measured, or when it's silent.
    private(set) var mixLoudness: Double?
    /// Its loudest sample, dBFS.
    private(set) var mixPeak: Double?
    private(set) var measuringLoudness = false
    @ObservationIgnored private var loudnessTask: Task<Void, Never>?

    /// Called with the play position (timeline seconds) while playing.
    @ObservationIgnored var onTime: ((Double) -> Void)?
    /// Called when playback reaches the end.
    @ObservationIgnored var onFinished: (() -> Void)?

    @ObservationIgnored private var loaded: [SourceID: LoadedSource] = [:]
    /// Cleaned-up voice copies (Voice Clean-up), opened once each.
    @ObservationIgnored private var voiceFiles: [URL: LoadedSource] = [:]
    @ObservationIgnored private var voices: [SourceID: AVAssetTrack] = [:]
    /// Face paths for Shorts that follow the speaker (SHORT-004), set by the session.
    @ObservationIgnored var faces: [SourceID: FaceTrack] = [:]
    /// Background blur's prepared outlines, per recording (`MaskStore`).
    @ObservationIgnored var masks: [SourceID: MaskStore] = [:]
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    /// Watches whether AVFoundation accepted the current item (it can refuse the picture
    /// part, playing only the sound).
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var duration: Double = 0

    // Seeking: only one seek runs at a time. While it runs, newer targets replace each other,
    // and the newest one runs next. This keeps scrubbing responsive instead of queueing up
    // hundreds of stale seeks.
    @ObservationIgnored private var seekInFlight = false
    @ObservationIgnored private var pendingSeek: Double?

    init() {
        // Don't wait to buffer ahead before starting: local files are fast.
        player.automaticallyWaitsToMinimizeStalling = false
        // 30 updates a second is enough for the playhead and the word highlight.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.seekInFlight else { return }
                self.onTime?(time.seconds)
            }
        }
    }

    // MARK: Rebuilding after edits

    /// While a take records along to the playback (screen over playback, a voiceover, a camera
    /// layer): a rebuild (e.g. a transcript arriving) would restart the player and put it out of
    /// step with the take, so the latest one waits until the take ends.
    var holdsRebuilds = false {
        didSet {
            guard !holdsRebuilds, let (resolved, project, package) = heldUpdate else { return }
            heldUpdate = nil
            update(resolved: resolved, project: project, package: package, playhead: player.currentTime().seconds)
        }
    }
    @ObservationIgnored private var heldUpdate: (ResolvedVideo, Project, URL?)?

    /// Rebuilds the playable composition from the current edit and puts the picture back at
    /// `playhead`. Called after every change to the project (cuts, undo, imports…).
    func update(resolved: ResolvedVideo, project: Project, package: URL?, playhead: Double) {
        if holdsRebuilds { heldUpdate = (resolved, project, package); return }
        buildTask?.cancel()
        buildTask = Task { [weak self] in
            guard let self else { return }
            // Open any files we haven't opened yet. Missing ones are listed, not fatal.
            var missing: [String] = []
            let used = resolved.usedSources         // (a Set: build it once, not per source)
            for source in project.sources where !source.isBlank && used.contains(source.id) {
                // (Opened again if its file moved: found with Locate…, or copied off a card.)
                if loaded[source.id] != nil, loadedFrom[source.id] == source.location { continue }
                loaded[source.id] = nil
                guard let url = MediaFiles.url(for: source, package: package) else { missing.append(source.name); continue }
                do {
                    loaded[source.id] = try await LoadedSource.load(url); loaded[source.id]?.isScreen = source.kind == .screen
                    loadedFrom[source.id] = source.location
                }
                catch { missing.append(source.name) }
            }
            // "Fix sync" can change without the file being opened again.
            for source in project.sources { loaded[source.id]?.pictureDelay = source.pictureDelay ?? 0 }
            // Recordings with Voice Clean-up play their cleaned copy, once it's ready.
            var voices: [SourceID: AVAssetTrack] = [:]
            for (id, url) in VoiceProcessor.readyCopies(project: project, package: package, used: resolved.usedSources) {
                if voiceFiles[url] == nil { voiceFiles[url] = await VoiceProcessor.load(url) }
                voices[id] = voiceFiles[url]?.audio
            }
            await Silence.prepare()
            guard !Task.isCancelled else { return }
            self.voices = voices
            missingFiles = missing
            install(resolved, project: project, at: playhead)
        }
    }

    private func install(_ resolved: ResolvedVideo, project: Project, at playhead: Double) {
        let wasPlaying = isPlaying
        duration = resolved.duration
        guard !resolved.segments.isEmpty else {
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            return
        }
        do {
            // Text with a picture in front of it is drawn into the picture, in its place in the
            // stack; the rest of the text is drawn on top as views (ItemOverlays).
            let under = resolved.textUnderPictures
            let text = under.isEmpty ? nil : CaptionOverlays(project: project, resolved: resolved, only: under)
            let (composition, videoComposition, audioMix) = try CompositionBuilder.build(
                resolved, sources: loaded, voices: voices, captions: text, faces: faces, masks: masks)
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = videoComposition
            item.audioMix = audioMix
            // Sped-up or slowed stretches (scaled in the composition) keep the voice's pitch.
            item.audioTimePitchAlgorithm = .spectral
            problem = nil
            watchEnd(of: item)
            watchStatus(of: item)
            #if DEBUG     // -testValidateTo file: writes what AVFoundation thinks of the composition
            if let path = UserDefaults.app.string(forKey: "testValidateTo") {
                CompositionCheck.write(videoComposition, asset: composition, to: path)
            }
            #endif
            player.replaceCurrentItem(with: item)
            seek(to: playhead)
            if wasPlaying { player.play() }
            measureLoudness(resolved)
        } catch {
            problem = "Couldn't build the video: \(error.localizedDescription)"
        }
    }

    /// Measures the mix's loudness once editing pauses for 3 s (each edit restarts the wait).
    /// It reads only the sound of a separately built copy of the composition: the player's
    /// audio taps can't be shared.
    private func measureLoudness(_ resolved: ResolvedVideo) {
        loudnessTask?.cancel()
        loudnessTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled,
                  let (composition, _, audioMix) = try? CompositionBuilder.build(resolved, sources: loaded, voices: voices) else { return }
            measuringLoudness = true
            defer { if !Task.isCancelled { measuringLoudness = false } }
            // A fresh copy that nothing else uses, so it's safe to hand to the background.
            let built = BuiltMix(composition: composition, audioMix: audioMix)
            guard let analyzer = try? await built.measure(), !Task.isCancelled else { return }
            mixLoudness = analyzer.integrated
            mixPeak = analyzer.peakDB.isFinite ? analyzer.peakDB : nil
        }
    }

    // MARK: Transport

    func play(from time: Double) {
        isPlaying = true
        // Still loading the files: `install` starts playing once the video is ready.
        guard player.currentItem != nil else { return }
        // At the end, start again from the beginning.
        if time >= duration - 0.05 { seek(to: 0) } else if abs(player.currentTime().seconds - time) > 0.05 { seek(to: time) }
        player.play()
    }

    /// Starts playing from `time` at exactly host-clock time `hostTime` (seconds), so a screen
    /// recording started at the same instant lines up with the playback (REC-010).
    func play(from time: Double, atHostTime hostTime: Double) async {
        guard player.currentItem != nil else { return }
        await player.seek(to: CMTime(seconds: time, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
        isPlaying = true
        player.setRate(1, time: CMTime(seconds: time, preferredTimescale: 600_000),
                       atHostTime: CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000))
    }

    /// Carries on playing from where it is, at host time `hostTime` (after a pause in recording).
    func resume(atHostTime hostTime: Double) {
        guard player.currentItem != nil else { return }
        isPlaying = true
        player.setRate(1, time: player.currentTime(), atHostTime: CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000))
    }

    /// Where the playback is now, by its own clock (to check it's in step with a recording).
    var currentSeconds: Double { player.currentTime().seconds }

    func pause() {
        player.pause()
        isPlaying = false
    }

    /// Exact (frame-accurate) seek. Rapid calls while scrubbing are coalesced.
    func seek(to time: Double) {
        guard player.currentItem != nil else { return }
        if seekInFlight { pendingSeek = time; return }
        seekInFlight = true
        Task {
            // The async version avoids spike gotcha 7 (completion handler on the calling thread).
            await player.seek(to: CMTime(seconds: time, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
            seekInFlight = false
            if let next = pendingSeek {
                pendingSeek = nil
                seek(to: next)
            }
        }
    }

    /// If AVFoundation refuses the item, say so over the preview instead of staying black.
    private func watchStatus(of item: AVPlayerItem) {
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "unknown error"
            Task { @MainActor in self?.problem = "The preview can't play this edit: \(message)" }
        }
    }

    private func watchEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = false
                self.onFinished?()
            }
        }
    }
}
