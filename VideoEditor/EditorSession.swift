import Foundation
import Observation
import EditorCore

/// What's selected. One selection is shared by the transcript, timeline, preview and
/// inspector, so selecting something in one view shows it in all of them (handoff §6).
enum Selection: Equatable {
    case none
    /// A run of kept words, in play order (`from` may come after `through` while dragging).
    case words(from: WordID, through: WordID)
    /// A layer item (title, caption, image…).
    case item(ItemID)
    /// Two or more things picked with ⇧- or ⌘-click, to copy, delete or save as a combo
    /// together (QUICK-001, FLOW-001): layer items, and whole scenes (by their first piece).
    case items(Set<ItemID>, scenes: Set<SegmentID> = [])
    /// The pause after a word.
    case gap(afterWord: WordID)
    /// A stretch of the timeline (seconds), dragged out on the scene row. Delete cuts it,
    /// whatever is in it: words, pauses, sounds that weren't transcribed.
    case range(TimeRange)
}

/// Which pane has keyboard focus (⌃` toggles between transcript and timeline).
enum FocusedPane { case transcript, timeline }

/// Everything one editor window needs: the project (via `Editor`), the playhead, the
/// selection, and cached derived data. Views read from it and call its methods; they never
/// change the project directly.
@MainActor
@Observable
final class EditorSession {
    let editor: Editor
    var videoID: VideoID

    // MARK: Playhead and playback
    /// Timeline time in seconds. The transcript's current word, the timeline playhead and the
    /// preview frame all follow this one value (handoff §6.1).
    var playhead: Double = 0
    /// Plays real media. Nil for the sample project, which has no media files: there a timer
    /// moves the playhead instead, so the views can still be tried out.
    let playback: PlaybackEngine?
    var isPlaying: Bool { playback?.isPlaying ?? timerPlaying }
    private var timerPlaying = false
    @ObservationIgnored private var playTimer: Timer?

    /// The project's folder on disk (`My Video.vedproj`). Nil for the sample, which isn't saved.
    /// (Changes when the project is renamed: its folder moves.)
    private(set) var packageURL: URL?

    // MARK: Selection and UI state
    var selection: Selection = .none
    var focusedPane: FocusedPane = .transcript
    var libraryVisible = true
    var inspectorVisible = true
    /// Shown in an alert when an edit is refused.
    var lastError: String?
    /// Something worth knowing that isn't an error (e.g. why YouTube won't show the chapters
    /// just copied), shown as an alert with this title and text.
    var notice: (title: String, text: String)?
    /// Set while an agent's API call runs (AI-002): edits are labelled with it and grouped
    /// into one undo step per run.
    @ObservationIgnored var agentOrigin: Origin?
    /// The run the edits belong to, when known (one ⌘K request).
    @ObservationIgnored var agentRun: UUID?
    /// Why an agent's edit was refused (reported back to the agent, not shown as an alert).
    @ObservationIgnored var agentError: String?
    /// `lastError` when the agent's call started: if it changes during the call, the agent
    /// caused it, so it's reported to the agent instead of shown.
    @ObservationIgnored var lastErrorBeforeAgent: String?
    /// The last agent that edited, and when (the toolbar shows "editing" for a moment).
    var lastAgentEdit: (name: String, time: Date)?

    /// The recorder (Record ▸ Camera, REC-001) and whether its panel is open.
    let recorder = Recorder()
    var recorderShown = false

    /// The command bar (⌘K) is open, and its assistant (QUICK-008).
    var commandBarShown = false
    /// The marker whose note is being typed (M, or Edit Note…), shown as a small sheet.
    var markerDraft: MarkerDraft?
    let assistant = AssistantRun()

    /// The combo name prompt (Save as Combo, Rename) is showing (FLOW-001).
    var comboPrompt: ComboPrompt?
    /// The combo palette (;) is showing.
    var comboPaletteShown = false
    /// Image search (OVL-007): where the chosen image goes, in timeline seconds. Set to open
    /// the search sheet (right-click ▸ Insert Image… or ⇧⌘I); nil when it's closed.
    var imageSearchTime: Double?
    /// B-roll search (Pixabay): where the chosen clip goes. Set to open the sheet; nil when closed.
    var brollSearchTime: Double?
    /// The Animate sheet (ANIM-001) for these words; nil when it's closed.
    var animateRequest: AnimateRequest?
    /// The animation plan for the whole video (ANIM-005): kept while the project is open, so
    /// closing the Plan Animations sheet doesn't lose it; nil = none yet.
    var animationPlan: AnimationPlanDraft?
    /// Whether the Plan Animations sheet is showing.
    var animationPlanShown = false
    /// AI animations being made: what each is called and how far along, for the Jobs list.
    var makingAnimations: [UUID: AnimationJob] = [:]
    #if DEBUG
    /// Tests: where animation requests go instead of the AI provider (no key needed).
    @ObservationIgnored var animationEndpoint: URL?
    #endif
    /// Music or sound-effect search: where the chosen file goes and what's searched for. Set to
    /// open the sheet; nil when closed.
    var audioSearch: AudioSearchRequest?
    /// The transcript's Find & replace bar is open (TXT-009).
    var findBarShown = false
    /// What it searches for and replaces with (kept while the bar is closed).
    var findQuery = ""
    var findReplacement = ""
    /// Background transcription progress per source (0…1). Filled by the analysis jobs later.
    var transcribing: [SourceID: Double] = [:]

    init(project: Project, package: URL? = nil, transcribing: [SourceID: Double] = [:]) {
        editor = Editor(project: project)
        videoID = project.videos[0].id
        packageURL = package
        playback = package == nil ? nil : PlaybackEngine()
        self.transcribing = transcribing

        if package != nil {
            // Every edit is appended to the project's audit log (FLOW-004), wherever the
            // project is now.
            editor.onApply = { [weak self] tx, _ in
                if let package = self?.packageURL { try? ProjectStore.appendToLog(tx, in: package) }
            }
        }
        playback?.onTime = { [weak self] t in self?.playhead = t }
        playback?.onFinished = { [weak self] in guard let self else { return }; self.playhead = self.duration }
        watchForEdits()
        projectChanged()
        findUnplacedRecordings()
    }

    /// Takes in the project's recordings folder that never finished: a recording that was
    /// interrupted (the app crashed or the Mac lost power). The file is playable up to the last
    /// couple of seconds (REC-009); the window offers to add it. A take that finished and was
    /// then undone is just an unused take (Takes in the sidebar), not one of these.
    var unplacedRecordings: [URL] = []

    private func findUnplacedRecordings() {
        guard let packageURL else { return }
        let folder = packageURL.appending(path: "recordings")
        // A take recorded onto the Mac for this project (it's on a drive) that never moved in.
        if !AppState.isRunningTests {
            RecordingStaging.collectLeftovers(for: project.id, computerFolder: AppState.projectsFolder, recordings: folder)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        unplacedRecordings = Self.interruptedTakes(files, sources: project.sources, folder: folder)
    }

    /// The .mov files that aren't in the project and whose take never finished (`TakeList.remember`
    /// notes every take that does).
    static func interruptedTakes(_ files: [URL], sources: [SourceMedia], folder: URL) -> [URL] {
        let used = Set(sources.map(\.location.path))
        return files.filter {
            $0.pathExtension.lowercased() == "mov" && !used.contains("recordings/" + $0.lastPathComponent)
                && !TakeList.finished(TakeList.takeName(of: $0), in: folder)
        }
    }

    /// "Leave It in the Folder": it stays a take (in Takes), and isn't asked about again.
    func leaveUnplacedRecordings() {
        if let folder = recordingsFolder {
            for url in unplacedRecordings { TakeList.remember(.camera, take: TakeList.takeName(of: url), in: folder) }
        }
        unplacedRecordings = []
    }

    /// Adds the interrupted takes at the end of the video.
    func addUnplacedRecordings() {
        let files = unplacedRecordings
        unplacedRecordings = []
        Task {
            for url in files { await placeTake([url], mode: .camera, placement: .scene, sound: .keepScene, at: duration) }
        }
    }

    /// Runs `projectChanged` after every change to the project, whatever caused it (an edit,
    /// undo, redo, "Revert" in History). `withObservationTracking` fires once, so it re-arms
    /// itself each time.
    private func watchForEdits() {
        withObservationTracking { _ = editor.revision } onChange: { [weak self] in
            Task { @MainActor in
                self?.projectChanged()
                self?.watchForEdits()
            }
        }
    }

    /// Runs `body` with the agent's call paused: for a tool that waits (for an export to
    /// finish, or to read a file). While it waits, what the user does is their own: their edits aren't
    /// labelled with the agent's name, and their errors show as alerts instead of going to the
    /// agent. (Without this, everything during a 50-second wait counted as the agent's.)
    func pausingAgent<T>(_ body: () async throws -> T) async rethrows -> T {
        // An error the agent caused before the wait is still the agent's.
        if lastError != lastErrorBeforeAgent, agentError == nil {
            agentError = lastError
            lastError = lastErrorBeforeAgent
        }
        let (origin, run) = (agentOrigin, agentRun)
        agentOrigin = nil
        agentRun = nil
        defer {
            agentOrigin = origin
            agentRun = run
            lastErrorBeforeAgent = lastError      // errors from the wait are the user's
        }
        return try await body()
    }

    /// Saves the project, rebuilds what the player plays, and starts transcribing any new
    /// recordings.
    func projectChanged() {
        if playhead > duration { playhead = duration }
        guard let packageURL else { return }
        do { try ProjectStore.save(project, to: packageURL) }
        catch { lastError = "Couldn't save the project: \(error.localizedDescription)" }
        prepareFaceTracks()
        playback?.faces = faceTracks
        prepareBlurMasks()
        playback?.masks = blurMasks
        playback?.update(resolved: resolved, project: project, package: packageURL, playhead: playhead)
        loadWaveforms()
        prepareVoiceCopies()
        startNextTranscription()
        translateChangedSubtitles()
    }

    // MARK: Background jobs

    /// Running background jobs (transcribing, Voice Clean-up, finding faces, blur outlines,
    /// waveforms…), so they can be stopped when the project closes.
    @ObservationIgnored private var jobs: [Task<Void, Never>] = []
    /// Set by `close()`: no new jobs start after that.
    @ObservationIgnored private(set) var isClosed = false

    /// Starts a background job that's stopped (cancelled) when the project closes. Write
    /// `startJob { [weak self] in … }` like a `Task`.
    @discardableResult
    func startJob(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task { @MainActor in await work() }
        if isClosed { task.cancel() } else { jobs.append(task) }
        return task
    }

    /// The project is closing (another one is opening): stops playback and every background
    /// job, so nothing keeps working (or using the GPU) for a project that's gone. Their
    /// results weren't saved yet, so they start again the next time the project opens.
    func close() {
        isClosed = true
        playback?.pause()
        for job in jobs { job.cancel() }
        jobs = []
        for task in translationTasks.values { task.cancel() }
        translationTasks = [:]
        exportJob.cancel()
    }

    // MARK: Translation (background)

    /// Progress (0…1) of running translations, per captions item.
    var translating: [ItemID: Double] = [:]
    /// What the last translation cost, e.g. shown in the caption inspector (NFR-007).
    var lastTranslationCost: Double?
    @ObservationIgnored var translationTasks: [ItemID: Task<Void, Never>] = [:]
    /// Sentences already sent for translation automatically, per subtitles item, so one that
    /// comes back untranslated isn't sent again and again (Translate in the inspector still can).
    @ObservationIgnored var autoTranslated: [ItemID: Set<String>] = [:]
    @ObservationIgnored var autoTranslateTask: Task<Void, Never>?
    /// A caption style being adjusted in the inspector (a slider mid-drag, a colour being
    /// picked): the preview shows it at once; it's saved as an edit when the change settles.
    var captionStyleDraft: (item: ItemID, style: CaptionStyle)?
    @ObservationIgnored var captionStyleCommit: Task<Void, Never>?
    /// The look of a title while it's being adjusted in the inspector (shown at once, saved
    /// as one edit when the change settles), like `captionStyleDraft`.
    var titleStyleDraft: (item: ItemID, style: TitleStyle)?
    /// Bumped when saved styles or the default change (they're kept in UserDefaults, which
    /// SwiftUI doesn't watch), so lists of styles redraw.
    var libraryVersion = 0
    /// Bumped when a take is renamed (the names are kept in a file, which SwiftUI doesn't watch).
    var takeNamesVersion = 0
    @ObservationIgnored var titleStyleCommit: Task<Void, Never>?

    // MARK: Export (background)

    /// The Export popover is open (toolbar button or File ▸ Export…).
    var showExportPanel = false
    /// The running (or last) export.
    let exportJob = ExportJob()

    /// Why export isn't possible right now, or nil when it is.
    var exportBlocker: String? {
        if exportJob.isRunning { return "An export is already running." }
        return renderBlocker
    }

    /// Why the video can't be rendered right now (export, or a clip saved to the library).
    var renderBlocker: String? {
        if packageURL == nil { return "Open or create a project to export." }
        if resolved.duration <= 0 { return "The video is empty." }
        if !cleaningVoice.isEmpty { return "Voice Clean-up is still being prepared (see Jobs)." }
        if video.followsFace, !findingFaces.isEmpty { return "The speaker's face is still being found (see Jobs)." }
        if blurStillPreparing { return "The background blur is still being prepared (see Jobs)." }
        if let missing = playback?.missingFiles, !missing.isEmpty {
            return "Some recordings can't be found: \(missing.joined(separator: ", "))."
        }
        return nil
    }

    /// Exports the edited video to `url`, plus `<name>.srt` next to it (as spoken) if
    /// `subtitles`, and `<name>.<code>.srt` in each of `languages` (translated by Claude while
    /// the video exports; CAP-006). Runs in the background; editing carries on (the export uses
    /// the edit as it was).
    func export(to url: URL, codec: ExportCodec, subtitles: Bool, languages: [SubtitleLanguage] = []) {
        guard exportBlocker == nil, var exporter = makeExporter(to: url, codec: codec) else { return }
        if youTubeLoudness { exporter.loudnessTarget = Self.loudnessTarget }
        let srt = subtitles ? Subtitles.srt(Subtitles.cues(project: project, video: video, resolved: resolved)) : nil
        var translate: (@Sendable () async throws -> [String: String])?
        if subtitles, !languages.isEmpty {
            let (project, video, package, key) = (project, video, packageURL, APIKeyStore.key)
            translate = { try await SubtitleTranslations.files(project: project, video: video, package: package,
                                                               languages: languages, apiKey: key) }
        }
        exportJob.start(exporter, subtitles: srt, translate: translate) { [weak self] in self?.lastError = $0 }
    }

    /// An exporter for the open video as it is now (the files, cleaned-up voices, face paths,
    /// blur outlines and captions it needs), writing to `url`.
    func makeExporter(to url: URL, codec: ExportCodec) -> Exporter? {
        guard let packageURL else { return nil }
        var files: [SourceID: URL] = [:]
        for id in resolved.usedSources {
            if let source = project.source(id), let file = MediaFiles.url(for: source, package: packageURL) {
                files[id] = file
            }
        }
        var exporter = Exporter(resolved: resolved, files: files, codec: codec, destination: url)
        exporter.voices = VoiceProcessor.readyCopies(project: project, package: packageURL, used: resolved.usedSources)
        exporter.faces = faceTracks
        exporter.masks = blurMasks
        exporter.screens = Set(project.sources.filter { $0.kind == .screen }.map(\.id))
        exporter.pictureDelays = Dictionary(uniqueKeysWithValues: project.sources.compactMap { s in s.pictureDelay.map { (s.id, $0) } })
        exporter.captions = CaptionOverlays(project: project, resolved: resolved)
        return exporter
    }

    func cancelExport() { exportJob.cancel() }

    /// Face paths for following the speaker in Shorts (SHORT-004), and the ones being found.
    var faceTracks: [SourceID: FaceTrack] = [:]
    var findingFaces: [SourceID: Double] = [:]
    @ObservationIgnored var failedFaceTracks: Set<SourceID> = []

    /// Background blur's prepared outlines (FX-001), and the ones being made (0…1).
    var blurMasks: [SourceID: MaskStore] = [:]
    var makingMasks: [SourceID: Double] = [:]
    /// Files being copied off a camera or memory card into the project, by name (0…1).
    var copyingMedia: [String: Double] = [:]
    /// A stretch being saved into the library (LIB-004): its name and progress (0…1).
    var savingToLibrary: (name: String, progress: Double)?
    @ObservationIgnored var savingToLibraryTask: Task<Void, Never>?
    /// Scenes whose colour Neutralise is measuring (FX-002), by their first piece.
    var neutralising: Set<SegmentID> = []
    @ObservationIgnored var failedMasks: Set<SourceID> = []

    /// Voice Clean-up copies being made, per recording (0…1).
    var cleaningVoice: [SourceID: Double] = [:]
    /// "Even out scenes" is measuring.
    var levellingScenes = false
    /// Voice Clean-up copies that failed this session; not tried again until the project reopens.
    @ObservationIgnored var failedVoiceCopies: Set<URL> = []

    // MARK: Waveforms (background)

    /// Loudness per recording, for the timeline's waveform. Filled in the background.
    var waveforms: [SourceID: Waveform] = [:]
    @ObservationIgnored private var waveformsRequested: Set<SourceID> = []

    /// Loads (or measures) the waveform of every recording that doesn't have one yet.
    private func loadWaveforms() {
        guard let packageURL else { return }
        for source in project.sources where source.kind != .image && !waveformsRequested.contains(source.id) {
            guard let url = MediaFiles.url(for: source, package: packageURL) else { continue }
            waveformsRequested.insert(source.id)
            let id = source.id
            let cache = WaveformStore.cacheURL(package: packageURL, source: id)
            startJob { [weak self] in
                if let waveform = await WaveformStore.load(mediaURL: url, cacheURL: cache) {
                    self?.waveforms[id] = waveform
                }
            }
        }
    }

    // MARK: Transcription (background job)

    @ObservationIgnored private var transcriptionRunning = false
    /// Recordings whose transcription failed this session; not retried until the project reopens.
    @ObservationIgnored private var failedTranscriptions: Set<SourceID> = []
    /// Recordings to transcribe again even though they have a transcript (Transcribe Again).
    @ObservationIgnored private var transcribeAgainQueue: Set<SourceID> = []

    /// True when there's at least one recording that can be transcribed.
    var canTranscribeAgain: Bool { packageURL != nil && project.sources.contains { $0.kind != .image && !$0.isBlank } }

    /// Transcribes every recording in the project again, e.g. after the recogniser improved.
    /// The old transcript stays until the new one is ready; titles anchored to words and word
    /// corrections carry over (`Project.setTranscript`).
    func transcribeAgain() {
        for source in project.sources where source.kind != .image {
            transcribeAgainQueue.insert(source.id)
            failedTranscriptions.remove(source.id)
        }
        startNextTranscription()
    }

    /// Transcribes the next recording that has no transcript yet. One at a time, because
    /// whisper uses the whole GPU.
    private func startNextTranscription() {
        guard let packageURL, !transcriptionRunning else { return }
        // Only recordings get transcribed: not images, and not library files (intros,
        // overlays, music), where whisper would just invent words over the music.
        guard let source = project.sources.first(where: {
            $0.kind != .image && !$0.isBlank && !MediaLibrary.contains($0.location.path)
                && !failedTranscriptions.contains($0.id)
                // A Screen & Camera take's screen has no sound: it gets its camera's words.
                && Recordings.voiceFile(for: $0, in: project) == nil
                && (project.transcript(for: $0.id) == nil || transcribeAgainQueue.contains($0.id))
                && MediaFiles.url(for: $0, package: packageURL) != nil
        }), let url = MediaFiles.url(for: source, package: packageURL) else { return }

        let id = source.id
        transcriptionRunning = true
        transcribing[id] = 0
        var transcriber = Transcriber(sourceURL: url,
                                      workFolder: packageURL.appending(path: "cache/transcribe/\(id)"))
        transcriber.vocabulary = VocabularyStore.vocabulary
        startJob { [weak self] in
            do {
                let result = try await transcriber.run { p in
                    Task { @MainActor in if self?.transcribing[id] != nil { self?.transcribing[id] = p } }
                }
                self?.finishTranscription(id, result)
            } catch {
                self?.failTranscription(id, source.name, error)
            }
        }
    }

    private func finishTranscription(_ id: SourceID, _ result: Transcriber.Result) {
        transcribing[id] = nil
        transcriptionRunning = false
        transcribeAgainQueue.remove(id)
        // Not an edit: not undoable, and kept in every undo snapshot (Editor.addAnalysis).
        // The revision change saves the project and starts the next transcription.
        editor.addAnalysis { $0.setTranscript(Transcript(source: id, words: result.words, pauses: result.pauses)) }
        // A camera recorded with a screen: the screen take gets the same words.
        if let camera = project.transcript(for: id),
           let take = project.sources.first(where: { Recordings.voiceFile(for: $0, in: project)?.id == id }) {
            editor.addAnalysis { $0.setTranscript(Recordings.borrowedTranscript(for: take.id, from: camera)) }
        }
    }

    /// Screen takes recorded before they got their camera's words (opening a project).
    func giveScreenTakesTheirWords() {
        let needing = Recordings.screenTakesNeedingWords(project)
        guard !needing.isEmpty else { return }
        editor.addAnalysis { project in
            for (take, camera) in needing { project.setTranscript(Recordings.borrowedTranscript(for: take, from: camera)) }
        }
    }

    private func failTranscription(_ id: SourceID, _ name: String, _ error: Error) {
        transcribing[id] = nil
        transcriptionRunning = false
        failedTranscriptions.insert(id)
        transcribeAgainQueue.remove(id)
        lastError = "Couldn't transcribe \"\(name)\". \(error.localizedDescription)"
        startNextTranscription()
    }

    /// The window shell starts on the sample project from the mockups, with the title selected.
    static func sample() -> EditorSession {
        let (project, transcribing) = SampleProject.make()
        let session = EditorSession(project: project, transcribing: transcribing)
        if let title = SampleProject.titleItem(in: project) {
            session.selection = .item(title)
            if let t = session.resolved.itemTimes[title]?.start { session.playhead = t + 0.6 }
        }
        return session
    }

    // MARK: Derived data (cached per project revision)

    var project: Project { editor.project }
    var video: Video { project.video(videoID) ?? project.videos[0] }

    /// What the transcript and timeline are drawn from: the project's revision *and* which
    /// video is showing. Switching to a Short isn't an edit (the revision stays the same), so
    /// views that only watched the revision kept showing the previous video.
    struct ContentKey: Equatable { let revision: Int; let video: VideoID }
    var contentKey: ContentKey { ContentKey(revision: editor.revision, video: videoID) }

    @ObservationIgnored private var cachedRevision = -1
    @ObservationIgnored private var cachedVideo: VideoID?
    @ObservationIgnored private var cachedResolved: ResolvedVideo?
    @ObservationIgnored private var cachedCues: [ItemID: [CaptionCue]] = [:]
    @ObservationIgnored private var cachedDurations: [VideoID: Double] = [:]
    // The transcript tokens also show transcription progress, so they have their own key.
    @ObservationIgnored private var tokensKey: (revision: Int, video: VideoID, transcribing: [SourceID: Double])?
    @ObservationIgnored private var cachedTokens: [ScriptToken] = []
    @ObservationIgnored private var cachedCutsAndGaps: (cuts: [Double], gaps: [TimeRange])?
    @ObservationIgnored private var cachedTextUnderPictures: Set<ItemID>?

    /// Timeline times for everything. Rebuilt only when the project changes or another video
    /// is shown (not on every transcription progress update).
    var resolved: ResolvedVideo {
        refreshCache()
        return cachedResolved!
    }

    /// The transcript as tokens (words, gaps, cut markers, dividers…).
    var scriptTokens: [ScriptToken] {
        refreshCache()
        let progress = transcribing             // the transcript placeholder shows progress
        if let key = tokensKey, key.revision == cachedRevision, key.video == videoID, key.transcribing == progress {
            return cachedTokens
        }
        tokensKey = (cachedRevision, videoID, progress)
        cachedTokens = Script.tokens(project: project, video: video, transcribing: progress,
                                     untranscribed: Set(project.sources.filter { MediaLibrary.contains($0.location.path) }.map(\.id)),
                                     resolved: cachedResolved)
        cachedCutsAndGaps = nil
        return cachedTokens
    }

    /// Cut markers and gaps on the timeline (the same ones the transcript shows), worked out
    /// once per edit: the header counter and ⌥← / ⌥→ read them often.
    var timelineCutsAndGaps: (cuts: [Double], gaps: [TimeRange]) {
        let tokens = scriptTokens               // (clears the cached value when they change)
        if let cached = cachedCutsAndGaps { return cached }
        let result = TimelineData.cutsAndGaps(resolved: resolved, tokens: tokens)
        cachedCutsAndGaps = result
        return result
    }

    /// Titles and captions with an image or video in front of them (QUICK-010): the player draws
    /// these into the picture, so the preview's text views only stand in for them. Worked out
    /// once per edit (the preview overlays read it on every frame).
    var textUnderPictures: Set<ItemID> {
        refreshCache()
        if let cached = cachedTextUnderPictures { return cached }
        let result = resolved.textUnderPictures
        cachedTextUnderPictures = result
        return result
    }

    /// How long a video of the project is (the library's video rows), worked out once per edit.
    func duration(of other: Video) -> Double {
        if other.id == videoID { return resolved.duration }
        refreshCache()
        if let d = cachedDurations[other.id] { return d }
        let d = ResolvedVideo(project: project, video: other).duration
        cachedDurations[other.id] = d
        return d
    }

    private func refreshCache() {
        let revision = editor.revision          // reading it makes SwiftUI views depend on it
        let current = videoID                  // switching to a Short rebuilds everything too
        guard revision != cachedRevision || cachedResolved == nil || current != cachedVideo else { return }
        if revision != cachedRevision { cachedDurations = [:] }
        cachedVideo = current
        cachedResolved = ResolvedVideo(project: project, video: video)
        cachedCues = [:]
        cachedCutsAndGaps = nil
        cachedTextUnderPictures = nil
        cachedRevision = revision
    }

    /// The cues of a captions item (empty for other items), cached until the next edit.
    func captionCues(_ item: Item) -> [CaptionCue] {
        refreshCache()
        if let cues = cachedCues[item.id] { return cues }
        guard case .captions(let c) = item.content else { return [] }
        let cues = CaptionCues.cues(item: item, captions: c, resolved: resolved, project: project)
        cachedCues[item.id] = cues
        return cues
    }

    var duration: Double { resolved.duration }
    var currentWord: WordID? { resolved.word(at: playhead) }

    var selectedItem: (item: Item, layer: Layer)? {
        if case .item(let id) = selection { return video.item(id) }
        return nil
    }

    /// Every selected layer item (one or several).
    var selectedItemIDs: Set<ItemID> {
        switch selection {
        case .item(let id): [id]
        case .items(let ids, _): ids
        default: []
        }
    }

    /// Selected scenes (⇧-click on the scene row), by the id of their first piece.
    var selectedSceneIDs: Set<SegmentID> {
        if case .items(_, let scenes) = selection { return scenes }
        return []
    }

    func isSelected(_ id: ItemID) -> Bool { selectedItemIDs.contains(id) }

    /// Selects these items and scenes: none, one item (its inspector shows) or several things.
    func select(items ids: Set<ItemID>, scenes: Set<SegmentID> = []) {
        if scenes.isEmpty, ids.count <= 1 {
            selection = ids.first.map { .item($0) } ?? .none
        } else {
            selection = .items(ids, scenes: scenes)
        }
    }

    /// ⇧- or ⌘-click: adds an item to the selection, or takes it out again.
    func toggleSelected(_ id: ItemID) {
        var ids = selectedItemIDs
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        select(items: ids, scenes: selectedSceneIDs)
    }

    /// The first piece of the scene containing spine piece `id`.
    func sceneStart(of id: SegmentID) -> SegmentID? {
        guard let i = video.spine.firstIndex(where: { $0.id == id }) else { return nil }
        return video.scene(containing: i).first.map { video.spine[$0].id }
    }

    /// ⇧- or ⌘-click on the scene row: adds the whole scene there to the selection (with its
    /// transitions), or takes it out again, e.g. to save an intro and its music as a combo.
    func toggleSceneSelected(at time: Double) {
        guard let placed = resolved.segment(at: time), let id = sceneStart(of: placed.segment.id) else { return }
        var scenes = selectedSceneIDs
        if scenes.contains(id) { scenes.remove(id) } else { scenes.insert(id) }
        select(items: selectedItemIDs, scenes: scenes)
    }

    /// A click on the scene row: selects that whole scene (Delete then removes it).
    func selectScene(at time: Double) {
        guard let placed = resolved.segment(at: time), let id = sceneStart(of: placed.segment.id) else { return }
        select(items: [], scenes: [id])
    }

    /// Right-click ▸ Delete Scene: removes the whole scene there, with its words.
    func deleteScene(at time: Double) {
        selectScene(at: time)
        guard !selectedSceneIDs.isEmpty else { return }
        deleteSelection()
    }

    // MARK: Actions

    /// Applies an edit through the Editor (so it can be undone). Refused edits show an alert.
    /// During an agent's call (`agentOrigin` set), the edit joins that agent's run (one undo
    /// step for the whole run, AI-009) and a refusal goes back to the agent instead.
    func perform(_ ops: [EditOperation], label: String) {
        if let agentOrigin {
            do { try editor.applyAsRun(ops, label: label, origin: agentOrigin, run: agentRun) } catch { agentError = "\(error)" }
            return
        }
        do { try editor.apply(ops, label: label) } catch { lastError = "\(error)" }
    }

    func perform(_ op: EditOperation, label: String) { perform([op], label: label) }

    func seek(to time: Double) {
        playhead = min(max(0, time), duration)
        playback?.seek(to: playhead)
    }

    func togglePlay() {
        if let playback {
            if playback.isPlaying { playback.pause() } else { playback.play(from: playhead) }
            return
        }
        if timerPlaying {
            playTimer?.invalidate(); playTimer = nil; timerPlaying = false
        } else {
            timerPlaying = true
            let start = Date(), from = playhead >= duration ? 0 : playhead
            playTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.playhead = from + Date().timeIntervalSince(start)
                    if self.playhead >= self.duration { self.togglePlay() }
                }
            }
        }
    }

    /// J / L: jump back or forward 5 seconds.
    func skip(_ seconds: Double) { seek(to: playhead + seconds) }

    /// Delete / Backspace: cuts the selected words, removes a gap's pause, or deletes an item.
    func deleteSelection() {
        switch selection {
        case .words(let a, let b):
            // Words of a voiceover (the transcript shows its words) cut the voiceover only.
            if transcriptLayer != nil { cutTranscriptLayerWords(from: a, through: b) }
            else { perform(.deleteWords(videoID, from: a, through: b), label: "Cut words") }
            selection = .none
        case .item(let id):
            perform(.deleteItems(videoID, [id]), label: "Delete item")
            selection = .none
        case .items(let ids, let scenes):
            // Items first, then the scenes from last to first (so earlier times stay put).
            var ops: [EditOperation] = ids.isEmpty ? [] : [.deleteItems(videoID, Array(ids))]
            let ranges = scenes.compactMap { id in
                video.spine.firstIndex { $0.id == id }.map { resolved.sceneTime(of: $0) }
            }
            ops += ranges.sorted { $0.start > $1.start }.map { .deleteRange(videoID, $0) }
            let label = ids.isEmpty ? (scenes.count == 1 ? "Delete scene" : "Delete \(scenes.count) scenes")
                : "Delete \(ids.count + scenes.count) items"
            perform(ops, label: label)
            selection = .none
        case .gap:
            // Delete on a selected pause removes all of it, from the end of one word to the
            // start of the next. The words keep their small pads (WordTiming.pad), so ~0.1 s
            // remains and they don't collide. Unlike the Pauses tool, this also removes sounds
            // in the gap (a breath, an "ehm"): you chose this pause yourself.
            guard let span = selectedGapSpan else { return }
            perform(.deleteRange(videoID, span), label: "Remove pause")
            selection = .none
            seek(to: span.start)
        case .range(let range):
            perform(.deleteRange(videoID, range), label: "Cut")
            selection = .none
            seek(to: range.start)
        case .none:
            break
        }
    }

    // MARK: Pauses (EDIT-003/004)

    /// Pauses in the edited video that the pause tools can shorten, cached per revision.
    var pauses: [TimelinePause] {
        let revision = editor.revision
        if revision != cachedPausesRevision || cachedPausesVideo != videoID {
            cachedPausesVideo = videoID
            cachedPauses = Pauses.find(project: project, video: video, resolved: resolved)
            cachedPausesRevision = revision
        }
        return cachedPauses
    }
    @ObservationIgnored private var cachedPauses: [TimelinePause] = []
    @ObservationIgnored private var cachedPausesRevision = -1
    @ObservationIgnored private var cachedPausesVideo: VideoID?

    /// True when some recording has pause data (transcribed with the current version).
    var hasPauseData: Bool { project.transcripts.contains { !$0.pauses.isEmpty } }

    /// Shortens (or, with `length` 0, removes) every pause longer than `minimum`. One undo step.
    func shortenPauses(longerThan minimum: Double, to length: Double) {
        if video.hasVoiceover(in: project) {
            lastError = Self.voiceoverPausesMessage
            return
        }
        let label = length == 0 ? "Remove pauses" : "Shorten pauses"
        perform(.shortenPauses(videoID, longerThan: minimum, to: length), label: label)
    }

    /// Why pauses aren't shortened in a video spoken by a voiceover.
    static let voiceoverPausesMessage = "This video's speech is a voiceover, so the footage's own pauses aren't the ones you hear: shortening them would cut picture under the voiceover and push it out of sync. To tighten it, take pauses out of the voiceover itself: select it on the timeline, press S at each end of a pause and delete the middle."

    /// S: split the clip under the playhead, starting a new scene there (EDIT-007). With a
    /// sound or video on a layer selected (e.g. a voiceover) under the playhead, that's split
    /// instead, leaving the scenes alone.
    func splitAtPlayhead() {
        if case .items(let ids, let scenes) = selection {
            splitSelectionAtPlayhead(ids, scenes: scenes)
            return
        }
        if splitSelectedItemAtPlayhead() { return }
        perform(.split(videoID, at: playhead), label: "Split")
    }

    /// Splits the selected layer item at the playhead into two items, and selects the part
    /// after it (so Delete removes the rest). False if nothing like that is selected there.
    @discardableResult
    func splitSelectedItemAtPlayhead() -> Bool {
        guard case .item(let id) = selection,
              let layer = video.layers.first(where: { $0.items.contains { $0.id == id } }),
              let item = layer.items.first(where: { $0.id == id }),
              let (first, second) = resolved.split(item, at: playhead) else { return false }
        perform([.updateItem(videoID, first), .insertItem(videoID, layer.id, second)], label: "Split \(item.label)")
        selection = .item(second.id)
        return true
    }

    /// Right-click ▸ Split Here on a layer item: puts the playhead at `time` and splits the item
    /// there (the part after it selected, ready for the next split or Delete). False if it
    /// can't be split there (too near an end).
    @discardableResult
    func splitItem(_ id: ItemID, at time: Double) -> Bool {
        selection = .item(id)
        seek(to: time)
        return splitSelectedItemAtPlayhead()
    }

    /// S with several things selected (⇧-click a scene and the sounds under it): splits each
    /// of them that the playhead is over, in one step, so they stay cut in the same place.
    /// The parts after the playhead stay selected, ready for the next split or Delete.
    private func splitSelectionAtPlayhead(_ ids: Set<ItemID>, scenes: Set<SegmentID>) {
        var ops: [EditOperation] = []
        var selected = ids
        for layer in video.layers {
            for item in layer.items where ids.contains(item.id) {
                guard let (first, second) = resolved.split(item, at: playhead) else { continue }
                ops += [.updateItem(videoID, first), .insertItem(videoID, layer.id, second)]
                selected.insert(second.id)
                selected.remove(first.id)
            }
        }
        // A selected scene under the playhead is split too.
        let underPlayhead = resolved.segment(at: playhead).flatMap { sceneStart(of: $0.segment.id) }
        let splitsScene = underPlayhead.map { scenes.contains($0) } ?? false
        if splitsScene { ops.append(.split(videoID, at: playhead)) }
        guard !ops.isEmpty else { return }
        perform(ops, label: "Split")
        // The scene after the split replaces the one before it in the selection.
        var selectedScenes = scenes
        if splitsScene, let before = underPlayhead,
           let after = resolved.segment(at: playhead + 0.001).flatMap({ sceneStart(of: $0.segment.id) }), after != before {
            selectedScenes.remove(before)
            selectedScenes.insert(after)
        }
        select(items: selected, scenes: selectedScenes)
    }

    /// Sets (or, with nil, removes) the transition into the scene starting with `segment` (OVL-003).
    func setTransition(_ segment: SegmentID, _ transition: Transition?) {
        perform(.setTransition(videoID, segment, transition), label: transition?.kind.name ?? "Remove transition")
    }

    /// "+" between two scenes: a blank scene (black, silent) of `duration` seconds, to fill
    /// with titles, images or a recording (EDIT-008).
    func insertBlankScene(at time: Double, duration: Double = 3) {
        perform(.insertBlankScene(videoID, at: time, duration: duration), label: "Insert scene")
        if let placed = resolved.segments.first(where: { abs($0.timeline.start - time) < 0.05 && project.source($0.segment.source)?.isBlank == true }) {
            seek(to: placed.timeline.start)
        }
    }

    /// Removes a split: the two scenes become one again. Scenes from different recordings
    /// join too: the later one carries on the earlier one (no gap, no transition).
    func joinScenes(_ segment: SegmentID) { perform(.joinScenes(videoID, segment), label: "Join scenes") }

    /// The scene boundaries that Join Scenes removes for the selected scenes (⇧-click two or
    /// more on the scene row): every boundary from the first selected scene to the last, so
    /// anything between them joins in too. Empty when fewer than two scenes are selected.
    var selectedSceneJoins: [SegmentID] {
        let starts = selectedSceneIDs.compactMap { id in video.spine.firstIndex { $0.id == id } }
        guard starts.count >= 2, let first = starts.min(), let last = starts.max() else { return [] }
        return (first + 1...last).filter { video.startsScene($0) }.map { video.spine[$0].id }
    }

    /// Join Scenes for the selection: the selected scenes (and any between them) become one,
    /// in one undo step, and that scene stays selected.
    func joinSelectedScenes() {
        let joins = selectedSceneJoins
        guard !joins.isEmpty else { return }
        let firstScene = selectedSceneIDs.compactMap { id in video.spine.firstIndex { $0.id == id } }.min().map { video.spine[$0].id }
        // Last boundary first: joining one never moves the pieces of the boundaries before it.
        perform(joins.reversed().map { .joinScenes(videoID, $0) }, label: "Join scenes")
        if let firstScene { select(items: [], scenes: [firstScene]) }
    }

    /// For right-click ▸ Join with Previous Scene: the first piece of the scene at `time`, or
    /// nil when that's the first scene (nothing before it to join).
    func previousSceneJoin(at time: Double) -> SegmentID? {
        guard let placed = resolved.segment(at: time), let id = sceneStart(of: placed.segment.id),
              let i = video.spine.firstIndex(where: { $0.id == id }), video.startsScene(i) else { return nil }
        return id
    }

    /// Clicking a cut marker restores the words.
    func restore(_ marker: CutMarker) {
        perform(.restore(videoID, source: marker.source, range: marker.range), label: "Restore \"\(marker.removedText)\"")
    }

    /// Enter / double-click on a word: text-only correction (never cuts).
    /// Its sentence's language is checked again from the corrected text, in the same step.
    func correct(_ word: WordID, to text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        perform([.correctWord(word, text: text)] + languageOps(correcting: word, to: trimmed), label: "Correct word")
    }

    /// The correction box was emptied: the word is cut, as if it had been selected and
    /// deleted (a double-click is the usual way to pick out one word).
    func cutWord(_ word: WordID) {
        selection = .words(from: word, through: word)
        deleteSelection()
    }

    /// Select All in the transcript (⌘A, or the header button): every word it shows, e.g. to
    /// subtitle the whole video in one go.
    func selectAllWords() {
        let ids = scriptTokens.compactMap { token -> WordID? in
            if case .word(let id, _, _) = token { return id } else { return nil }
        }
        guard let first = ids.first, let last = ids.last else { return }
        selection = .words(from: first, through: last)
    }

    func updateItem(_ item: Item, label: String) { perform(.updateItem(videoID, item), label: label) }

    // MARK: Renaming the project

    /// Something is writing into the project folder right now (transcription, export, Studio
    /// Sound, translation), so it can't be moved yet.
    var busyWithFiles: String? {
        if !transcribing.isEmpty { return "a transcription" }
        if exportJob.isRunning { return "an export" }
        if !cleaningVoice.isEmpty { return "Voice Clean-up" }
        if !translating.isEmpty { return "a translation" }
        if !findingFaces.isEmpty { return "face finding" }
        if !makingMasks.isEmpty { return "background blur" }
        return nil
    }

    /// Whether this is the project at `url`. (Compared as paths: a folder's URL may or may not
    /// end in "/".)
    func isProject(at url: URL) -> Bool {
        packageURL?.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// The project's folder was moved (renamed): carry on from there, with the new name.
    /// Not an edit: the name isn't undone with ⌘Z, and the undo history stays.
    func projectMoved(to package: URL, name: String) {
        packageURL = package
        editor.addAnalysis { $0.name = name }       // saves the project at its new place
    }

    /// The Rename Project prompt is showing (toolbar ▸ project name, or File ▸ Rename Project…).
    var renamingProject = false
    /// The Rename Video prompt and the Delete Video question are showing (toolbar ▸ project name).
    var renamingVideo = false
    var deletingVideo = false
    /// The "New Short with AI…" brief box (toolbar ▸ project name).
    var shortBriefShown = false
    /// Update Skill from My Changes… (toolbar ▸ project name): the sheet is open.
    var updatingSkill = false

    func undo() { editor.undo(); clampAfterEdit() }
    func redo() { editor.redo(); clampAfterEdit() }

    private func clampAfterEdit() {
        // Undoing "New Short" while it's open: back to the long-form.
        if project.video(videoID) == nil, let first = project.videos.first {
            videoID = first.id
            selection = .none
            playhead = 0
            projectChanged()
        }
        if playhead > duration { playhead = duration }
        let ids = selectedItemIDs, scenes = selectedSceneIDs
        if !ids.isEmpty || !scenes.isEmpty {
            select(items: ids.filter { video.item($0) != nil },
                   scenes: scenes.filter { id in video.spine.contains { $0.id == id } })
        }
    }
}
