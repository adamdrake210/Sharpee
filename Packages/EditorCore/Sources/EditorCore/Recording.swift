import Foundation

/// Where a new recording goes (REC-003/004/005), chosen before recording and switchable after.
public enum RecordingPlacement: String, Codable, Sendable, CaseIterable {
    /// Into the main video at the playhead: the scene is split there and the rest moves later.
    case scene
    /// Over the video as a layer, from the playhead, without changing the video's timing.
    case layer
}

/// Whose sound plays when a recording is a layer (REC-004).
public enum RecordingSound: String, Codable, Sendable, CaseIterable {
    /// The scene's sound; the layer is picture only. The usual case.
    case keepScene
    /// The recording's sound; the scene under it is muted.
    case recording
    /// Both together.
    case both
}

/// Timestamps for a recording that can be paused (REC-008): the file contains only what was
/// recorded, with no gap where it was paused. Feed it each sample's capture time (seconds on
/// the host clock); it gives the time to write it at, or nil while paused or before the start.
public struct RecordingClock: Sendable {
    private var start: Double?
    private var pausedTotal = 0.0
    private var pausedAt: Double?
    /// When recording carries on after the last pause. A resume can be set a moment ahead (so
    /// the video playing along restarts with it); samples from before then are dropped, or they
    /// would land before the last ones in the file, which makes the writer fail.
    private var resumedAt: Double?

    public init() {}

    /// Starts the clock at the first sample (time 0 in the file).
    public mutating func begin(at time: Double) { if start == nil { start = time } }

    public mutating func pause(at time: Double) { if pausedAt == nil, start != nil { pausedAt = time } }

    public mutating func resume(at time: Double) {
        guard let p = pausedAt else { return }
        pausedTotal += max(0, time - p)
        pausedAt = nil
        resumedAt = time
    }

    /// Where a sample captured at `time` goes in the file.
    public func fileTime(for time: Double) -> Double? {
        guard let start, pausedAt == nil, time >= start, time >= (resumedAt ?? start) else { return nil }
        return time - start - pausedTotal
    }

    /// How long has been recorded at host time `now` (the timer in the recorder).
    public func recorded(at now: Double) -> Double {
        guard let start else { return 0 }
        return max(0, (pausedAt ?? now) - start - pausedTotal)
    }
}

public enum Recordings {
    /// The edit that puts a finished recording into a video at `time`.
    public static func placeOperations(_ source: SourceMedia, placement: RecordingPlacement, sound: RecordingSound,
                                       at time: Double, video videoID: VideoID, project: Project, layout: CameraLayout = .standard) -> [EditOperation] {
        guard let video = project.video(videoID) else { return [] }
        let resolved = ResolvedVideo(project: project, video: video)
        let at = max(0, min(time, resolved.duration))
        var ops: [EditOperation] = project.source(source.id) == nil ? [.addSource(source)] : []
        switch effective(placement, in: video) {
        case .scene:
            ops.append(.insertScene(videoID, Segment(source: source.id, range: TimeRange(0, source.duration)), at: at))
        case .layer:
            ops += layerOperations(source, sound: sound, span: TimeRange(at, at + source.duration),
                                   video: video, resolved: resolved, layout: layout)
        }
        return ops
    }

    /// A recording as a layer item over `span`, on a free "Recordings" layer: a screen fills the
    /// frame; a camera is laid out by `layout` (REC-006; by default a bubble bottom right).
    static func layerOperations(_ source: SourceMedia, sound: RecordingSound, span: TimeRange,
                                video: Video, resolved: ResolvedVideo, bubble forceBubble: Bool = false,
                                layout: CameraLayout = .standard) -> [EditOperation] {
        var ops: [EditOperation] = []
        let aspect = source.pixelWidth > 0 ? Double(source.pixelHeight) / Double(source.pixelWidth) : 9.0 / 16
        var item = Item(start: resolved.anchor(at: span.start), end: .absolute(0), content: .media(source.id, speechLocked: false))
        if source.kind == .screen && !forceBubble {
            item.transform = fitted(aspect: aspect, canvas: video.canvas)
        } else {
            item = layout.apply(to: item, aspect: aspect, canvas: video.canvas)
        }
        item.end = item.start.shifted(by: span.duration)
        if sound == .keepScene { item.volume = 0 }
        ops += insertOperations(item, video: video.id, kind: .video, newLayerName: "Recordings", during: span, resolved: resolved)
        if sound == .recording {
            ops.append(.setRangeVolume(video.id, TimeRange(span.start, min(span.end, resolved.duration)), 0))
        }
        return ops
    }

    /// A full-frame screen recording's position: the whole frame, or for a very different
    /// shape (one window, more than 20% taller or wider than the frame; a laptop display is ~15%) the biggest it can be
    /// while showing all of it, centred. `aspect` is the picture's height ÷ width in pixels.
    public static func fitted(aspect: Double, canvas: Canvas) -> Transform {
        let wide = Double(canvas.width) / Double(max(1, canvas.height))
        let height = aspect * wide                          // at full width, as a fraction of the frame's height
        if height > 1.2 {                                   // taller: as high as the frame
            let scale = 1 / height
            return Transform(x: (1 - scale) / 2, y: 0, scale: scale)
        }
        if height < 1 / 1.2 { return Transform(x: 0, y: (1 - height) / 2, scale: 1) }   // wider: full width, centred
        return Transform(x: 0, y: 0, scale: 1)
    }

    /// The edit that puts a Screen & Camera take into a video (REC-006): the screen into the
    /// scene (or as a full-screen layer) and the camera as a bubble over it, bottom right, both
    /// over the same stretch (the files start at the same moment). The microphone is in the
    /// camera's file, so the bubble plays it; as a layer with "keep the scene's sound", neither does.
    public static func placeScreenAndCamera(screen: SourceMedia, camera: SourceMedia, placement: RecordingPlacement,
                                            sound: RecordingSound, at time: Double, video videoID: VideoID,
                                            project: Project, layout: CameraLayout = .standard) -> [EditOperation] {
        guard let target = project.video(videoID) else { return [] }
        let placement = effective(placement, in: target)
        var ops = placeOperations(screen, placement: placement, sound: placement == .scene ? .both : sound,
                                  at: time, video: videoID, project: project)
        // The camera goes over the screen's stretch, in the video as it is after the screen went in.
        var after = project
        for op in ops { guard (try? after.apply(op)) != nil else { return ops } }
        guard let video = after.video(videoID) else { return ops }
        let resolved = ResolvedVideo(project: after, video: video)
        let start = resolved.segments.first { $0.segment.source == screen.id }?.timeline.start
            ?? video.layers.flatMap(\.items).first { if case .media(screen.id, _) = $0.content { true } else { false } }
                .flatMap { resolved.itemTimes[$0.id]?.start } ?? time
        if project.source(camera.id) == nil { ops.append(.addSource(camera)) }
        var cameraSound = sound
        if placement == .scene { cameraSound = .both }          // the take's own voice
        let cameraOps = layerOperations(camera, sound: cameraSound, span: TimeRange(start, start + camera.duration),
                                        video: video, resolved: resolved, bubble: true, layout: layout)
        // The bubble stays with the screen's footage wherever it goes (TakeCompanions.swift).
        return ops + lockingCompanion(cameraOps, companion: camera, take: screen.id, project: after, video: videoID)
    }

    /// The edit that puts a Phone & Camera take into a video (REC-012): like Screen & Camera,
    /// with the phone's screen (a `.screen` source, so it's shown whole, centred) in the scene
    /// or as a layer, and the camera over it in `layout`. Into the scene, a video with no
    /// background yet gets one (paper), so the sides of the frame aren't black. The phone's own
    /// sound (the app's) plays with it at `phoneVolume` (0…1; chosen in the recorder, since
    /// app sounds are often much louder than the voice over them).
    public static func placePhoneAndCamera(phone: SourceMedia, camera: SourceMedia, placement: RecordingPlacement,
                                           sound: RecordingSound, at time: Double, video videoID: VideoID,
                                           project: Project, layout: CameraLayout = .phone,
                                           phoneVolume: Double = 1) -> [EditOperation] {
        guard let target = project.video(videoID) else { return [] }
        var ops = placeScreenAndCamera(screen: phone, camera: camera, placement: placement, sound: sound, at: time,
                                       video: videoID, project: project, layout: layout)
        if effective(placement, in: target) == .scene, target.background == nil {
            ops.append(.setBackground(videoID, SceneBackground.phoneDefault))
        }
        let volume = min(1, max(0, phoneVolume))
        if volume < 1 {
            // The phone's piece, as placed by the operations so far: the scene's volume, or the
            // layer item's.
            var after = project
            for op in ops { guard (try? after.apply(op)) != nil else { return ops } }
            if let video = after.video(videoID) {
                if let piece = video.spine.first(where: { $0.source == phone.id }) {
                    ops.append(.setSceneVolume(videoID, piece.id, volume))
                } else if var item = video.layers.flatMap(\.items).first(where: { if case .media(phone.id, _) = $0.content { true } else { false } }) {
                    item.volume = volume
                    ops.append(.updateItem(videoID, item))
                }
            }
        }
        return ops
    }

    /// A video with no scenes yet has nothing for a layer to go over (it would be a muted bubble
    /// over an empty, zero-length timeline), so a take always goes in as the scene there.
    public static func effective(_ placement: RecordingPlacement, in video: Video) -> RecordingPlacement {
        video.spine.isEmpty ? .scene : placement
    }

    /// Repairs takes stranded that way before the rule above: in a video with no scenes, the
    /// first recorded camera or screen take sitting on a layer goes into the scene (with its own
    /// sound), and its layer goes if that leaves it empty. Run when a project opens.
    public static func strandedTakeOperations(project: Project) -> [EditOperation] {
        var ops: [EditOperation] = []
        for video in project.videos where video.spine.isEmpty {
            for layer in video.layers {
                for item in layer.items {
                    guard case .media(let id, _) = item.content, let source = project.source(id),
                          case .recorded = source.location, source.kind == .camera || source.kind == .screen else { continue }
                    ops += switchOperations(source, sound: .both, video: video.id, project: project)
                    if layer.items.allSatisfy({ if case .media(id, _) = $0.content { true } else { false } }) {
                        ops.append(.deleteLayer(video.id, layer.id))
                    }
                    break
                }
                if !ops.isEmpty { break }
            }
        }
        return ops
    }

    /// Where a recording is now: as scene pieces, or as a layer item.
    public static func placement(of source: SourceID, in video: Video) -> RecordingPlacement? {
        if video.spine.contains(where: { $0.source == source }) { return .scene }
        if video.layers.contains(where: { $0.items.contains { if case .media(source, _) = $0.content { true } else { false } } }) { return .layer }
        return nil
    }

    /// The edit that moves a recording from the scene into a layer at the same time, or from a
    /// layer into the scene at its start (REC-005: picked the wrong one before recording).
    public static func switchOperations(_ source: SourceMedia, sound: RecordingSound, video videoID: VideoID,
                                        project: Project) -> [EditOperation] {
        guard let video = project.video(videoID), let now = placement(of: source.id, in: video) else { return [] }
        let resolved = ResolvedVideo(project: project, video: video)
        switch now {
        case .scene:
            // Its pieces' stretch of the timeline (first to last) comes out; a layer goes over
            // the same time in the video that's left.
            let pieces = resolved.segments.filter { $0.segment.source == source.id }
            guard let first = pieces.first, let last = pieces.last else { return [] }
            let span = TimeRange(first.timeline.start, last.timeline.end)
            var after = project
            guard (try? after.apply(.deleteRange(videoID, span))) != nil, let left = after.video(videoID) else { return [] }
            let start = min(span.start, ResolvedVideo(project: after, video: left).duration)
            return [.deleteRange(videoID, span)]
                + layerOperations(source, sound: sound, span: TimeRange(start, start + span.duration),
                                  video: left, resolved: ResolvedVideo(project: after, video: left))
        case .layer:
            let items = video.layers.flatMap(\.items).filter { if case .media(source.id, _) = $0.content { true } else { false } }
            guard let start = items.compactMap({ resolved.itemTimes[$0.id]?.start }).min() else { return [] }
            return [.deleteItems(videoID, items.map(\.id)),
                    .insertScene(videoID, Segment(source: source.id, range: TimeRange(0, source.duration)), at: start)]
        }
    }
}


// MARK: - Recording a screen share along to playback (REC-010)

extension Recordings {
    /// The sync map for a recording made while the video played from timeline time `start`
    /// for `duration` seconds (file time 0 = playback at `start`; paused time is in neither).
    public static func overPlaybackSync(_ resolved: ResolvedVideo, start: Double, duration: Double) -> [SyncSpan] {
        let end = start + duration
        return resolved.segments.compactMap { placed in
            let a = max(start, placed.timeline.start), b = min(end, placed.timeline.end)
            // Only speech at normal speed (see `ResolvedVideo.locate`).
            guard b - a > 0.01, placed.segment.rate == 1 else { return nil }
            let from = placed.segment.range.start + (a - placed.timeline.start)
            return SyncSpan(recording: TimeRange(a - start, b - start), source: placed.segment.source,
                            sourceRange: TimeRange(from, from + (b - a)))
        }
    }

    /// The edit that puts a screen share recorded along to playback over the video: a full-frame
    /// layer locked to the speech it was recorded against, silent (the scene's sound carries on)
    /// unless the microphone was on.
    public static func placeOverPlayback(_ source: SourceMedia, start: Double, withSound: Bool,
                                         video videoID: VideoID, project: Project) -> [EditOperation] {
        guard let video = project.video(videoID) else { return [] }
        let resolved = ResolvedVideo(project: project, video: video)
        let sync = overPlaybackSync(resolved, start: start, duration: source.duration)
        var ops: [EditOperation] = project.source(source.id) == nil ? [.addSource(source)] : []
        let span = TimeRange(start, start + source.duration)
        var item = Item(start: resolved.anchor(at: start), end: .absolute(0), content: .media(source.id, speechLocked: true),
                        transform: Transform(x: 0, y: 0, scale: 1))
        item.end = item.start.shifted(by: span.duration)
        item.speechSync = sync
        if !withSound { item.volume = 0 }
        return ops + insertOperations(item, video: videoID, kind: .screen, newLayerName: "Screen shares", during: span, resolved: resolved)
    }

    /// "Unlock from speech": the item as an ordinary layer item where it is now (it no longer
    /// follows edits under it; it can be moved freely).
    public static func unlocked(_ item: Item, resolved: ResolvedVideo) -> Item {
        var free = item
        guard let pieces = resolved.lockedPieces[item.id], let first = pieces.first, let time = resolved.itemTimes[item.id] else {
            free.speechSync = nil
            return free
        }
        free.speechSync = nil
        if case .media(let id, _) = item.content { free.content = .media(id, speechLocked: false) }
        free.mediaOffset = first.recordingStart > 0.001 ? first.recordingStart : nil
        free.start = resolved.anchor(at: time.start)
        let length = time.duration
        free.end = free.start.shifted(by: length)
        return free
    }
}


// MARK: - The computer's sound, recorded alongside a take

extension Recordings {
    /// The edit that puts the computer's sound from a take (a separate sound file that starts at
    /// the same moment as the take) into the video at `time`: on its own "Computer sound" layer,
    /// so it can be turned down under the voice, muted or deleted without touching the take.
    /// `time` is in the video as it is *after* the take went in (`project` should include it).
    /// With `take` (the take's main file), it's locked to it, so it stays with it when it moves.
    public static func computerSoundOperations(_ source: SourceMedia, at time: Double, take: SourceID? = nil,
                                               video videoID: VideoID, project: Project) -> [EditOperation] {
        let ops = soundLayerOperations(source, at: time, layerName: computerSoundLayer, video: videoID, project: project)
        guard let take else { return ops }
        return lockingCompanion(ops, companion: source, take: take, project: project, video: videoID)
    }

    public static let computerSoundLayer = "Computer sound"
    public static let voiceoverLayer = "Voiceover"

    /// The edit that puts a voiceover (a sound-only take recorded from the playhead) on a
    /// "Voiceover" layer at `time`, attached to the words there. `footageVolume` (e.g. 0.3, or 0
    /// to mute) turns the video's own sound down under it; nil leaves it.
    public static func voiceoverOperations(_ source: SourceMedia, at time: Double, footageVolume: Double?,
                                           video videoID: VideoID, project: Project) -> [EditOperation] {
        // The footage is turned down first: that splits its scenes, and the voiceover is then
        // attached to the words of the video as it is after that.
        var ops: [EditOperation] = []
        var after = project
        if let footageVolume, let video = project.video(videoID) {
            let duration = ResolvedVideo(project: project, video: video).duration
            let start = max(0, min(time, duration))
            let end = min(duration, start + source.duration)
            let turnDown = EditOperation.setRangeVolume(videoID, TimeRange(start, end), footageVolume)
            if end - start > 0.05, (try? after.apply(turnDown)) != nil { ops.append(turnDown) }
        }
        return ops + soundLayerOperations(source, at: time, layerName: voiceoverLayer, video: videoID, project: after)
    }

    /// A sound file on a free layer called `layerName` (or a new one), from `time`.
    private static func soundLayerOperations(_ source: SourceMedia, at time: Double, layerName: String,
                                             video videoID: VideoID, project: Project) -> [EditOperation] {
        guard let video = project.video(videoID) else { return [] }
        let resolved = ResolvedVideo(project: project, video: video)
        let start = max(0, min(time, resolved.duration))
        let span = TimeRange(start, start + source.duration)
        var ops: [EditOperation] = project.source(source.id) == nil ? [.addSource(source)] : []
        var item = Item(start: resolved.anchor(at: start), end: .absolute(0), content: .media(source.id, speechLocked: false),
                        transform: Transform(x: 0, y: 0, scale: 1))
        item.end = item.start.shifted(by: span.duration)
        // A free layer of that name, or a new one.
        return ops + insertOperations(item, video: videoID, kind: .sound, named: layerName, newLayerName: layerName,
                                      during: span, resolved: resolved)
    }
}

extension Recordings {
    /// Operations that put `item` on the top free layer of `kind` (called `name`, if given)
    /// during `span`, adding a layer called `newLayerName` if there's no free one.
    static func insertOperations(_ item: Item, video: VideoID, kind: LayerKind, named name: String? = nil,
                                 newLayerName: String, during span: TimeRange, resolved: ResolvedVideo) -> [EditOperation] {
        if let free = resolved.freeLayer(kind, named: name, during: span) { return [.insertItem(video, free, item)] }
        let layer = Layer(name: newLayerName, kind: kind)
        return [.addLayer(video, layer), .insertItem(video, layer.id, item)]
    }
}
