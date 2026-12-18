import Foundation

/// A take's other files stay with the take. A Screen & Camera take is two files (the screen,
/// and the camera with the microphone), and "Record computer sound" adds a third; they all
/// start at the same moment. The take's main file goes into the scene; the others go on
/// layers over it. They're locked to the take (`Item.speechSync`, as for a screen share
/// recorded over playback), so wherever that take's footage plays (moved, cut, rearranged),
/// the matching moment of the camera and computer sound plays with it.
///
/// (They used to be attached to "the word at that time". A brand-new take has no words yet,
/// and a screen recording never has any, so that was the last word of the scene before it, and
/// moving that scene took the camera and computer sound away with it.)
extension Recordings {
    /// How a companion `length` seconds long stays with `take`: the take's own times when it's
    /// in the scene, or the take's lock when it's a layer locked to speech. nil otherwise.
    public static func companionSync(take: SourceID, length: Double, in video: Video) -> [SyncSpan]? {
        if video.spine.contains(where: { $0.source == take }) {
            return [SyncSpan(recording: TimeRange(0, length), source: take, sourceRange: TimeRange(0, length))]
        }
        for item in video.layers.flatMap(\.items) {
            guard case .media(take, _) = item.content, let sync = item.speechSync else { continue }
            let clipped = sync.compactMap { s -> SyncSpan? in
                let end = min(s.recording.end, length)
                guard end - s.recording.start > 0.01 else { return nil }
                return SyncSpan(recording: TimeRange(s.recording.start, end), source: s.source,
                                sourceRange: TimeRange(s.sourceRange.start, s.sourceRange.start + end - s.recording.start))
            }
            return clipped.isEmpty ? nil : clipped
        }
        return nil
    }

    /// `ops` with the item of `companion` they insert locked to `take` (in the video as it is
    /// after `ops`). Unchanged if the take can't be found there.
    static func lockingCompanion(_ ops: [EditOperation], companion: SourceMedia, take: SourceID,
                                 project: Project, video videoID: VideoID) -> [EditOperation] {
        var after = project
        for op in ops { guard (try? after.apply(op)) != nil else { return ops } }
        guard let video = after.video(videoID),
              let sync = companionSync(take: take, length: companion.duration, in: video) else { return ops }
        return ops.map { op in
            guard case .insertItem(let v, let layer, var item) = op, case .media(companion.id, _) = item.content else { return op }
            item.speechSync = sync
            item.mediaOffset = nil
            return .insertItem(v, layer, item)
        }
    }

    /// The take a recorded file belongs to, by name: "Take 7 camera" and "Take 7 computer
    /// sound" belong to "Take 7 screen" (Screen & Camera) or "Take 7" (one file).
    public static func take(of companion: SourceMedia, in project: Project) -> SourceMedia? {
        guard case .recorded = companion.location else { return nil }
        let name = companion.name
        let base: String
        if name.hasSuffix(" camera") { base = String(name.dropLast(" camera".count)) }
        else if name.hasSuffix(" computer sound") { base = String(name.dropLast(" computer sound".count)) }
        else { return nil }
        guard base.hasPrefix("Take ") else { return nil }
        return project.sources.first { s in
            guard case .recorded = s.location, s.id != companion.id else { return false }
            return s.name == base + " screen" || s.name == base
        }
    }

    /// Repairs takes recorded before the fix: a take's camera or computer sound that's no
    /// longer where its take is (it followed some other scene) goes back with its take, locked
    /// to it. Ones still in the right place, or moved on purpose to a take not in the video, are
    /// left alone.
    public static func reattachOperations(project: Project) -> [EditOperation] {
        var ops: [EditOperation] = []
        for video in project.videos {
            let resolved = ResolvedVideo(project: project, video: video)
            for item in video.layers.flatMap(\.items) where item.speechSync == nil {
                guard case .media(let id, _) = item.content, let companion = project.source(id),
                      let take = take(of: companion, in: project),
                      let sync = companionSync(take: take.id, length: companion.duration, in: video),
                      let now = resolved.itemTimes[item.id] else { continue }
                // Where the take's start (where the companion should start) plays now.
                var locked = item
                locked.speechSync = sync
                locked.mediaOffset = nil
                var test = project
                guard (try? test.apply(.updateItem(video.id, locked))) != nil,
                      let fixed = test.video(video.id).map({ ResolvedVideo(project: test, video: $0) })?.itemTimes[item.id]
                else { continue }
                if abs(fixed.start - now.start) > 0.05 || abs(fixed.end - now.end) > 0.05 {
                    ops.append(.updateItem(video.id, locked))
                }
            }
        }
        return ops
    }
}

// MARK: - A Screen & Camera take's words come from its camera

extension Recordings {
    /// The camera file recorded with a screen or phone take ("Take 7 camera" for "Take 7 screen"): the
    /// microphone is in it, so it's what the take's words are heard in. nil for other files.
    public static func voiceFile(for take: SourceMedia, in project: Project) -> SourceMedia? {
        // "Take 7 screen" (Screen & Camera) or "Take 7 phone" (Phone & Camera).
        guard take.kind == .screen, case .recorded = take.location,
              let suffix = [" screen", " phone"].first(where: { take.name.hasSuffix($0) }) else { return nil }
        let camera = String(take.name.dropLast(suffix.count)) + " camera"
        return project.sources.first { s in
            if case .recorded = s.location { s.name == camera && s.id != take.id } else { false }
        }
    }

    /// The screen take's transcript, from its camera's: the same words at the same times (the
    /// two files start at the same moment), as the take's own words (new IDs), so the scene can
    /// be edited by its text like any recording, and the camera, locked to it, follows.
    public static func borrowedTranscript(for take: SourceID, from camera: Transcript) -> Transcript {
        let words = camera.words.map { w -> Word in
            var copy = w
            copy.id = WordID()
            return copy
        }
        return Transcript(source: take, words: words, pauses: camera.pauses)
    }

    /// Screen takes whose transcript is missing or empty while their camera's has words.
    public static func screenTakesNeedingWords(_ project: Project) -> [(take: SourceID, camera: Transcript)] {
        project.sources.compactMap { take in
            guard let camera = voiceFile(for: take, in: project), let words = project.transcript(for: camera.id),
                  !words.words.isEmpty, project.transcript(for: take.id)?.words.isEmpty ?? true else { return nil }
            return (take.id, words)
        }
    }
}
