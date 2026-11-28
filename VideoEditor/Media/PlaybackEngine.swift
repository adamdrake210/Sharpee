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
    /// The last composition failed to build or play; shown over the preview.
    private(set) var problem: String?

    /// Called with the play position (timeline seconds) while playing.
    @ObservationIgnored var onTime: ((Double) -> Void)?
    /// Called when playback reaches the end.
    @ObservationIgnored var onFinished: (() -> Void)?

    @ObservationIgnored private var loaded: [SourceID: LoadedSource] = [:]
    /// Cleaned-up voice copies (Studio Sound), opened once each.
    @ObservationIgnored private var voiceFiles: [URL: LoadedSource] = [:]
    @ObservationIgnored private var voices: [SourceID: AVAssetTrack] = [:]
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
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

    /// Rebuilds the playable composition from the current edit and puts the picture back at
    /// `playhead`. Called after every change to the project (cuts, undo, imports…).
    func update(resolved: ResolvedVideo, project: Project, package: URL?, playhead: Double) {
        buildTask?.cancel()
        buildTask = Task { [weak self] in
            guard let self else { return }
            // Open any files we haven't opened yet. Missing ones are listed, not fatal.
            var missing: [String] = []
            for source in project.sources where !source.isBlank && resolved.usedSources.contains(source.id) {
                guard loaded[source.id] == nil else { continue }
                guard let url = MediaFiles.url(for: source, package: package) else { missing.append(source.name); continue }
                do { loaded[source.id] = try await LoadedSource.load(url) }
                catch { missing.append(source.name) }
            }
            // Recordings with Studio Sound play their cleaned copy, once it's ready.
            var voices: [SourceID: AVAssetTrack] = [:]
            for (id, url) in VoiceProcessor.readyCopies(project: project, package: package, used: resolved.usedSources) {
                if voiceFiles[url] == nil { voiceFiles[url] = await VoiceProcessor.load(url) }
                voices[id] = voiceFiles[url]?.audio
            }
            guard !Task.isCancelled else { return }
            self.voices = voices
            missingFiles = missing
            install(resolved, at: playhead)
        }
    }

    private func install(_ resolved: ResolvedVideo, at playhead: Double) {
        let wasPlaying = isPlaying
        duration = resolved.duration
        guard !resolved.segments.isEmpty else {
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            return
        }
        do {
            let (composition, videoComposition, audioMix) = try CompositionBuilder.build(resolved, sources: loaded, voices: voices)
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = videoComposition
            item.audioMix = audioMix
            problem = nil
            watchEnd(of: item)
            player.replaceCurrentItem(with: item)
            seek(to: playhead)
            if wasPlaying { player.play() }
        } catch {
            problem = "Couldn't build the video: \(error.localizedDescription)"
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
