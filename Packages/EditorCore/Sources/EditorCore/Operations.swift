import Foundation

/// Every change to a project is one of these (design doc §4.1). The UI, keyboard shortcuts,
/// the command bar and external agents all send the same values, which is what makes undo,
/// the audit log and the agent API consistent (NFR-006).
///
/// Operations are intent-level ("delete these words"), not field-level ("set x to 3"), so the
/// audit log reads like a list of edits and an LLM can produce them easily.
public enum EditOperation: Codable, Sendable, Hashable {
    // Transcript (shared across videos)
    case correctWord(WordID, text: String)                          // TXT-006: text only, never cuts
    case setLanguage(from: WordID, through: WordID, Language)       // override detection

    // Project-wide
    case setAnimationStyle(String?)                                 // ANIM-002: the project's animation style; nil = the default

    // Spine (per video)
    case deleteWords(VideoID, from: WordID, through: WordID)        // TXT-002: cut by text
    case restore(VideoID, source: SourceID, range: TimeRange)       // click a cut marker
    case split(VideoID, at: Double)                                 // EDIT-001: "S"
    case deleteRange(VideoID, TimeRange)                            // timeline selection: cut any stretch
    case trimSegment(VideoID, SegmentID, TimeRange)                 // drag a clip edge: new source range
    case shortenPauses(VideoID, longerThan: Double, to: Double)     // EDIT-003/004: the Pauses tool
    case shortenPausesAfter(VideoID, WordID, to: Double)            // EDIT-006: one selected gap
    /// Every gap between two spoken words longer than `longerThan` cut down to `to`, including any
    /// sound in it (a breath, an "ehm"): a fast-paced Short. (The Pauses tool only shortens
    /// silent pauses.)
    case tightenGaps(VideoID, longerThan: Double, to: Double)
    case setZoom(VideoID, SegmentID, Zoom?)                         // QUICK-006
    case setSceneZoom(VideoID, SegmentID, Zoom?)                    // QUICK-006: the whole scene containing that piece
    case setRangeZoom(VideoID, TimeRange, Zoom?)                    // QUICK-003/009: zoom only while these words play (timeline times)
    /// Plays a stretch of the timeline faster or slower (2 = twice as fast, 0.5 = slow motion,
    /// nil or 1 = normal), keeping the sound's pitch. The stretch gets shorter or longer;
    /// words, captions and word-anchored items follow.
    case setSpeed(VideoID, TimeRange, Double?)
    /// A freeze frame: the picture at timeline time `at` held for `duration` seconds, silent,
    /// put in there (the video gets that much longer).
    case insertFreeze(VideoID, at: Double, duration: Double)
    case setSceneVolume(VideoID, SegmentID, Double?)
    case setSceneBlur(VideoID, SegmentID, Blur?)                    // FX-001: background blur on one scene; nil = off
    case setAllScenesBlur(VideoID, Blur?)                           // FX-001: …on every scene with a person-type recording
    case setSceneColor(VideoID, SegmentID, ColorAdjust?)            // FX-002: colour of one scene; nil = unchanged
    /// FX-002: the same colour on every scene of one recording (they were lit the same), or of
    /// every recording when `source` is nil. nil colour = take it off.
    case setRecordingColor(VideoID, SourceID?, ColorAdjust?)
    case setRangeVolume(VideoID, TimeRange, Double?)                // AUD-001: part of a clip (timeline times); nil = 100%
    case setSceneCrop(VideoID, SegmentID, Double?)                  // SHORT-004: hand-set vertical crop for the scene; nil = follow
    case setFollowFace(VideoID, Bool)                               // SHORT-004: the crop follows the speaker's face
    case setVertical(VideoID, Bool)                                 // Short 9:16 or landscape 16:9
    case addMarker(VideoID, Marker)                                 // FLOW-002
    case updateMarker(VideoID, Marker)                              // replace by ID (note, status, place)
    case deleteMarkers(VideoID, [MarkerID])
    case setTranscriptLayer(VideoID, LayerID?)                      // the transcript shows a voiceover's words; nil = the scenes'
    case setBackground(VideoID, SceneBackground?)                   // REC-012: around a phone's screen; nil = black
    case setKenBurns(VideoID, SegmentID, KenBurns?)                 // FX-004: the whole scene containing that piece
    case setTransition(VideoID, SegmentID, Transition?)             // OVL-003: into the scene starting here
    case joinScenes(VideoID, SegmentID)                             // EDIT-007: undo a split
    case insertBlankScene(VideoID, at: Double, duration: Double)    // EDIT-008: "+" on a split
    case addSource(SourceMedia)                                     // LIB-001: a library file used in the project
    case setVoiceCleanup(SourceID, VoiceCleanup?)                   // AUD-002/003: Voice Clean-up, compressor; nil = off
    case setPictureDelay(SourceID, Double?)                         // "Fix sync": picture late by this many seconds; nil = in sync
    case setSourceLocation(SourceID, MediaLocation)                 // a file found again (Locate…) or copied into the project
    case renameSource(SourceID, String)                             // a take renamed in the library sidebar
    case insertScene(VideoID, Segment, at: Double)                  // LIB-001: media dropped between scenes
    case replaceScene(VideoID, SegmentID, Segment)                  // LIB-001: media dropped onto a blank scene
    /// Pasted or combo scenes (QUICK-001, FLOW-001): the pieces of a scene, with their look and
    /// the transition into it, put in as a new scene at `at` (splitting the scene there if it
    /// isn't a boundary), and the transition out of it set on the scene after.
    case insertScenes(VideoID, [Segment], at: Double, transitionOut: Transition?)
    /// Adds a recording to the project (if it isn't there yet) and places the whole of it at
    /// the end of the scene. Undo takes it out of the scene and the project again.
    case appendMedia(VideoID, SourceMedia)                          // import / drop a file

    // Videos (PROJ-001): the long-form plus Shorts, sharing the recordings and transcripts
    case addVideo(Video)                                            // SHORT-001: a new Short
    case renameVideo(VideoID, String)
    case deleteVideo(VideoID)                                       // never the last one

    // Layers
    case addLayer(VideoID, Layer)                                   // added at the front
    case insertItem(VideoID, LayerID, Item)
    case updateItem(VideoID, Item)                                  // replace by ID
    case deleteItems(VideoID, [ItemID])
    case moveLayer(VideoID, LayerID, StackMove)                     // QUICK-010: ⇧] / ⇧[
    /// Removes a layer and everything on it (right-click a layer's name in the timeline).
    case deleteLayer(VideoID, LayerID)
    case renameLayer(VideoID, LayerID, String)
    case addCaptions(VideoID, from: WordID, through: WordID, Captions) // QUICK-004, CAP-001/002/005
    /// Captions of a voiceover's words (`Captions.layer`) between two timeline times.
    case addLayerCaptions(VideoID, TimeRange, Captions)

    public enum StackMove: String, Codable, Sendable { case forward, backward, toFront, toBack }
}

public enum EditError: Error, Equatable, CustomStringConvertible {
    case unknownVideo, unknownWord, unknownLayer, unknownItem, unknownSegment, unknownMarker
    case wordsInDifferentRecordings
    case emptyText
    case nothingToCut
    case outsideVideo
    case notASceneStart
    case unknownSource
    case emptyMedia
    case lastVideo

    public var description: String {
        switch self {
        case .unknownVideo: "That video doesn't exist."
        case .unknownWord: "That word doesn't exist."
        case .unknownLayer: "That layer doesn't exist."
        case .unknownMarker: "That marker doesn't exist."
        case .unknownItem: "That item doesn't exist."
        case .unknownSegment: "That clip doesn't exist."
        case .wordsInDifferentRecordings: "The words must come from the same recording."
        case .emptyText: "A word can't be empty. Delete it instead to cut it."
        case .nothingToCut: "Nothing to cut there."
        case .outsideVideo: "That time is outside the video."
        case .notASceneStart: "There's no scene boundary there."
        case .unknownSource: "That media isn't in the project."
        case .emptyMedia: "That file has no video or sound to play."
        case .lastVideo: "A project needs at least one video."
        }
    }
}

// MARK: - Applying operations

extension Project {
    /// Applies one operation. Throws (and the Editor then discards the whole transaction)
    /// if the operation doesn't make sense, so a bad LLM edit never half-applies.
    public mutating func apply(_ op: EditOperation) throws {
        switch op {
        case .correctWord(let id, let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw EditError.emptyText }
            try updateWords(from: id, through: id) { $0.text = trimmed }

        case .setLanguage(let from, let through, let language):
            try updateWords(from: from, through: through) { $0.language = language }

        case .setAnimationStyle(let name):
            let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            animationStyle = clean.isEmpty ? nil : clean

        case .deleteWords(let videoID, let from, let through):
            try editVideo(videoID) { video, project in
                try Spine.deleteWords(in: &video, project: project, from: from, through: through)
            }

        case .restore(let videoID, let source, let range):
            try editVideo(videoID) { video, _ in Spine.restore(in: &video, source: source, range: range) }

        case .deleteRange(let videoID, let range):
            try editVideo(videoID) { video, project in
                let resolved = ResolvedVideo(project: project, video: video)
                let cut = TimeRange(max(0, range.start), min(resolved.duration, range.end))
                guard cut.duration > 0.001 else { throw EditError.nothingToCut }
                Spine.removeTimeline(cut, from: &video, resolved: resolved)
            }

        case .trimSegment(let videoID, let segmentID, let range):
            try editVideo(videoID) { video, project in
                let i = try video.spineIndex(of: segmentID)
                // Within the recording, and at least one frame long.
                let length = project.source(video.spine[i].source)?.duration ?? range.end
                let start = max(0, range.start), end = min(length, range.end)
                guard end - start >= 0.02 else { throw EditError.nothingToCut }
                video.spine[i].range = TimeRange(start, end)
            }

        case .shortenPauses(let videoID, let minimum, let length):
            try editVideo(videoID) { video, project in
                let pauses = Pauses.find(project: project, video: video).filter { $0.length > minimum + 0.001 }
                guard !pauses.isEmpty else { throw EditError.nothingToCut }
                Pauses.shorten(pauses, to: length, in: &video, project: project)
            }

        case .shortenPausesAfter(let videoID, let word, let length):
            try editVideo(videoID) { video, project in
                let pauses = Pauses.find(project: project, video: video).filter { $0.afterWord == word }
                guard pauses.contains(where: { $0.length > max(length, 2 * WordTiming.pad) + 0.001 }) else {
                    throw EditError.nothingToCut
                }
                Pauses.shorten(pauses, to: length, in: &video, project: project)
            }

        case .tightenGaps(let videoID, let longer, let length):
            try editVideo(videoID) { video, project in
                // Find the gaps, then cut them all in one pass.
                let resolved = ResolvedVideo(project: project, video: video)
                var cuts: [TimeRange] = []
                for (a, b) in zip(resolved.keptWords, resolved.keptWords.dropFirst()) {
                    guard let end = resolved.wordTimes[a]?.end, let start = resolved.wordTimes[b]?.start,
                          start - end > max(longer, length) + 0.001 else { continue }
                    cuts.append(TimeRange(end + length / 2, start - length / 2))
                }
                // (Nothing to tighten is fine: it's part of making every Short.)
                Spine.removeTimeline(cuts, from: &video, resolved: resolved)
            }

        case .split(let videoID, let time):
            try editVideo(videoID) { video, project in try Spine.split(in: &video, project: project, at: time) }

        case .setZoom(let videoID, let segmentID, let zoom):
            try editVideo(videoID) { video, _ in
                let i = try video.spineIndex(of: segmentID)
                video.spine[i].zoom = zoom
            }

        case .setSceneZoom(let videoID, let segmentID, let zoom):
            try editVideo(videoID) { video, _ in
                try video.setOnScene(of: segmentID, \.zoom, zoom)
            }

        case .setSceneBlur(let videoID, let segmentID, let blur):
            try editVideo(videoID) { video, _ in
                try video.setOnScene(of: segmentID, \.blur, blur?.clamped)
            }

        case .setAllScenesBlur(let videoID, let blur):
            try editVideo(videoID) { video, project in
                let b = blur?.clamped
                // Only scenes from camera recordings and video clips: a screen recording or a
                // photo has no person to keep sharp. Removing takes it off everywhere.
                for j in video.spine.indices {
                    let kind = project.source(video.spine[j].source)?.kind
                    if b == nil || kind?.canBlurBackground == true { video.spine[j].blur = b }
                }
            }

        case .setSceneColor(let videoID, let segmentID, let color):
            try editVideo(videoID) { video, _ in
                try video.setOnScene(of: segmentID, \.color, color?.storable)
            }

        case .setRecordingColor(let videoID, let source, let color):
            try editVideo(videoID) { video, _ in
                let c = color?.storable
                for j in video.spine.indices where source == nil || video.spine[j].source == source {
                    video.spine[j].color = c
                }
            }

        case .setSceneVolume(let videoID, let segmentID, let volume):
            try editVideo(videoID) { video, _ in
                let v = volume.map { min(Segment.maxVolume, max(0, $0)) }
                try video.setOnScene(of: segmentID, \.volume, v == 1 ? nil : v)
            }

        case .setRangeVolume(let videoID, let range, let volume):
            try editVideo(videoID) { video, project in
                let resolved = ResolvedVideo(project: project, video: video)
                guard range.end > range.start, range.start < resolved.duration else { throw EditError.outsideVideo }
                Spine.setVolume(volume.map { min(Segment.maxVolume, max(0, $0)) }, over: range, in: &video, resolved: resolved)
            }

        case .setRangeZoom(let videoID, let range, let zoom):
            try editVideo(videoID) { video, project in
                let resolved = ResolvedVideo(project: project, video: video)
                guard range.end > range.start, range.start < resolved.duration else { throw EditError.outsideVideo }
                Spine.set(\.zoom, to: zoom, over: range, in: &video, resolved: resolved)
            }

        case .setSpeed(let videoID, let range, let speed):
            try editVideo(videoID) { video, project in
                let resolved = ResolvedVideo(project: project, video: video)
                guard range.end > range.start, range.start < resolved.duration else { throw EditError.outsideVideo }
                let clamped = speed.map { min(Segment.speedLimits.upperBound, max(Segment.speedLimits.lowerBound, $0)) }
                Spine.set(\.speed, to: clamped == 1 ? nil : clamped, over: range, in: &video, resolved: resolved)
            }

        case .insertFreeze(let videoID, let time, let duration):
            guard duration >= 0.1 else { throw EditError.nothingToCut }
            try editVideo(videoID) { video, project in
                try Spine.insertFreeze(in: &video, project: project, at: time, duration: duration)
            }

        case .setSceneCrop(let videoID, let segmentID, let x):
            try editVideo(videoID) { video, _ in
                try video.setOnScene(of: segmentID, \.cropX, x.map { min(1, max(0, $0)) })
            }

        case .setFollowFace(let videoID, let on):
            try editVideo(videoID) { video, _ in video.followFace = on }

        case .setBackground(let videoID, let background):
            try editVideo(videoID) { video, _ in video.background = background == .black ? nil : background }

        case .setVertical(let videoID, let vertical):
            try editVideo(videoID) { video, _ in video.setVertical(vertical) }

        case .addMarker(let videoID, let marker):
            try editVideo(videoID) { video, _ in video.markers.append(marker) }

        case .updateMarker(let videoID, let marker):
            try editVideo(videoID) { video, _ in
                guard let i = video.markers.firstIndex(where: { $0.id == marker.id }) else { throw EditError.unknownMarker }
                video.markers[i] = marker
            }

        case .deleteMarkers(let videoID, let ids):
            try editVideo(videoID) { video, _ in
                let gone = Set(ids)
                video.markers.removeAll { gone.contains($0.id) }
            }

        case .setTranscriptLayer(let videoID, let layerID):
            try editVideo(videoID) { video, _ in
                if let layerID, video.layer(layerID) == nil { throw EditError.unknownLayer }
                video.transcriptLayer = layerID
            }

        case .setKenBurns(let videoID, let segmentID, let kenBurns):
            try editVideo(videoID) { video, _ in
                try video.setOnScene(of: segmentID, \.kenBurns, kenBurns)
            }

        case .setTransition(let videoID, let segmentID, let transition):
            try editVideo(videoID) { video, _ in
                let i = try video.spineIndex(of: segmentID)
                guard video.startsScene(i) else { throw EditError.notASceneStart }
                video.spine[i].transition = transition
            }

        case .joinScenes(let videoID, let segmentID):
            try editVideo(videoID) { video, _ in
                let i = try video.spineIndex(of: segmentID)
                guard video.startsScene(i) else { throw EditError.notASceneStart }
                Spine.join(in: &video, at: i)
            }

        case .insertBlankScene(let videoID, let time, let duration):
            guard duration > 0.05 else { throw EditError.nothingToCut }
            if !sources.contains(where: \.isBlank) { sources.append(.blank()) }
            let blank = sources.first(where: \.isBlank)!.id
            try editVideo(videoID) { video, project in
                try Spine.insertBlankScene(in: &video, project: project, blank: blank, at: time, duration: duration)
            }

        case .addSource(let media):
            guard media.duration > 0 else { throw EditError.emptyMedia }
            if source(media.id) == nil { sources.append(media) }

        case .setVoiceCleanup(let id, let cleanup):
            guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.unknownSource }
            sources[i].voice = cleanup?.isOn == true ? cleanup : nil

        case .setPictureDelay(let id, let delay):
            guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.unknownSource }
            // Up to a second either way; anything under a millisecond counts as in sync.
            let d = delay.map { min(1, max(-1, $0)) }
            sources[i].pictureDelay = d.flatMap { abs($0) < 0.001 ? nil : $0 }

        case .setSourceLocation(let id, let location):
            guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.unknownSource }
            guard !sources[i].isBlank else { throw EditError.unknownSource }
            sources[i].location = location

        case .renameSource(let id, let name):
            guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.unknownSource }
            let clean = name.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { throw EditError.emptyText }
            sources[i].name = clean

        case .insertScene(let videoID, let segment, let time):
            guard source(segment.source) != nil else { throw EditError.unknownSource }
            guard segment.range.duration > 0.05 else { throw EditError.emptyMedia }
            try editVideo(videoID) { video, project in
                let wasEmpty = Self.hasNoFootage(video, project)
                try Spine.insertScene(in: &video, project: project, segment: segment, at: time)
                if wasEmpty, let s = project.source(segment.source) { Self.takeShape(of: s, video: &video) }
            }

        case .insertScenes(let videoID, let pieces, let time, let transitionOut):
            guard !pieces.isEmpty else { throw EditError.emptyMedia }
            for piece in pieces { guard source(piece.source) != nil else { throw EditError.unknownSource } }
            try editVideo(videoID) { video, project in
                try Spine.insertScenes(in: &video, project: project, pieces: pieces, at: time, transitionOut: transitionOut)
            }

        case .replaceScene(let videoID, let segmentID, var segment):
            guard source(segment.source) != nil else { throw EditError.unknownSource }
            try editVideo(videoID) { video, _ in
                let i = try video.spineIndex(of: segmentID)
                // The new piece takes the old one's place, scene start and transition.
                segment.startsScene = video.spine[i].startsScene
                segment.joinsScene = video.spine[i].joinsScene
                segment.transition = video.spine[i].transition
                video.spine[i] = segment
            }

        case .appendMedia(let videoID, let media):
            guard media.duration > 0 else { throw EditError.emptyMedia }
            guard videos.contains(where: { $0.id == videoID }) else { throw EditError.unknownVideo }
            if source(media.id) == nil { sources.append(media) }
            try editVideo(videoID) { video, project in
                let wasEmpty = Self.hasNoFootage(video, project)
                video.spine.append(Segment(source: media.id, range: TimeRange(0, media.duration)))
                if wasEmpty { Self.takeShape(of: media, video: &video) }
            }

        case .addVideo(let video):
            videos.append(video)

        case .renameVideo(let videoID, let name):
            guard let v = videos.firstIndex(where: { $0.id == videoID }) else { throw EditError.unknownVideo }
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw EditError.emptyText }
            videos[v].name = name

        case .deleteVideo(let videoID):
            guard let v = videos.firstIndex(where: { $0.id == videoID }) else { throw EditError.unknownVideo }
            guard videos.count > 1 else { throw EditError.lastVideo }
            videos.remove(at: v)

        case .addLayer(let videoID, let layer):
            try editVideo(videoID) { video, _ in video.layers.append(layer) }

        case .insertItem(let videoID, let layerID, let item):
            try editVideo(videoID) { video, _ in
                guard let i = video.layers.firstIndex(where: { $0.id == layerID }) else { throw EditError.unknownLayer }
                video.layers[i].items.append(item)
            }

        case .updateItem(let videoID, let item):
            try editVideo(videoID) { video, _ in
                guard let (l, i) = video.indexOfItem(item.id) else { throw EditError.unknownItem }
                video.layers[l].items[i] = item
            }

        case .deleteItems(let videoID, let ids):
            try editVideo(videoID) { video, _ in
                for id in ids { guard video.indexOfItem(id) != nil else { throw EditError.unknownItem } }
                for l in video.layers.indices { video.layers[l].items.removeAll { ids.contains($0.id) } }
            }

        case .addCaptions(let videoID, let from, let through, let captions):
            try addCaptions(videoID, from: from, through: through, captions: captions)
        case .addLayerCaptions(let videoID, let range, let captions):
            try addLayerCaptions(videoID, range: range, captions: captions)

        case .renameLayer(let videoID, let layerID, let name):
            try editVideo(videoID) { video, _ in
                guard let i = video.layers.firstIndex(where: { $0.id == layerID }) else { throw EditError.unknownLayer }
                video.layers[i].name = name
            }

        case .deleteLayer(let videoID, let layerID):
            try editVideo(videoID) { video, _ in
                guard video.layer(layerID) != nil else { throw EditError.unknownLayer }
                video.layers.removeAll { $0.id == layerID }
                // Nothing may point at the deleted layer: the transcript goes back to the
                // scenes' words, and captions of its voiceover go back to the scenes' words too.
                if video.transcriptLayer == layerID { video.transcriptLayer = nil }
                for l in video.layers.indices {
                    for i in video.layers[l].items.indices {
                        guard case .captions(var c) = video.layers[l].items[i].content, c.layer == layerID else { continue }
                        c.layer = nil
                        video.layers[l].items[i].content = .captions(c)
                    }
                }
            }

        case .moveLayer(let videoID, let layerID, let move):
            try editVideo(videoID) { video, _ in
                guard let (i, target) = video.stackMove(layerID, move) else { throw EditError.unknownLayer }
                let layer = video.layers.remove(at: i)
                video.layers.insert(layer, at: target)
            }
        }
    }

    /// A video with nothing filmed in it yet (empty, or only blank scenes).
    private static func hasNoFootage(_ video: Video, _ project: Project) -> Bool {
        video.spine.allSatisfy { project.source($0.source)?.isBlank ?? true }
    }

    /// The first footage put into a video sets its shape: a clip filmed upright makes it a
    /// vertical Short, so phone footage fills the frame instead of being cropped to landscape.
    /// (Only that way round: landscape footage leaves a video as it is.) Undoing the drop
    /// undoes this too; the format menu under the preview switches it back by hand.
    private static func takeShape(of source: SourceMedia, video: inout Video) {
        if source.isPortrait, source.kind != .image, !video.canvas.isVertical { video.setVertical(true) }
    }

    /// Runs `body` on a copy of the video and stores it back.
    private mutating func editVideo(_ id: VideoID, _ body: (inout Video, Project) throws -> Void) throws {
        guard let i = videos.firstIndex(where: { $0.id == id }) else { throw EditError.unknownVideo }
        var video = videos[i]
        try body(&video, self)
        videos[i] = video
    }

    /// Changes every word from `from` through `through` (inclusive, same recording).
    private mutating func updateWords(from: WordID, through: WordID, _ change: (inout Word) -> Void) throws {
        for t in transcripts.indices {
            guard let a = transcripts[t].words.firstIndex(where: { $0.id == from }) else { continue }
            guard let b = transcripts[t].words.firstIndex(where: { $0.id == through }) else {
                throw project(hasWord: through) ? EditError.wordsInDifferentRecordings : EditError.unknownWord
            }
            for i in min(a, b)...max(a, b) { change(&transcripts[t].words[i]) }
            return
        }
        throw EditError.unknownWord
    }

    private func project(hasWord id: WordID) -> Bool { word(id) != nil }
}

extension Video {
    func indexOfItem(_ id: ItemID) -> (layer: Int, item: Int)? {
        for (l, layer) in layers.enumerated() {
            if let i = layer.items.firstIndex(where: { $0.id == id }) { return (l, i) }
        }
        return nil
    }
}

// MARK: - Spine editing

/// The rules for cutting and restoring the main recordings.
enum Spine {
    /// Cuts the words `from`…`through` (in play order) out of the video.
    ///
    /// The cut runs from the start of the first word to the start of the next kept word, so the
    /// pause *after* the deleted words goes with them and the pause *before* them stays. That
    /// leaves one natural pause instead of two pauses back to back.
    static func deleteWords(in video: inout Video, project: Project, from: WordID, through: WordID) throws {
        let resolved = ResolvedVideo(project: project, video: video)
        guard let a = resolved.keptWords.firstIndex(of: from),
              let b = resolved.keptWords.firstIndex(of: through) else { throw EditError.unknownWord }
        let first = resolved.keptWords[min(a, b)], last = resolved.keptWords[max(a, b)]
        let start = resolved.wordTimes[first]!.start
        var end = resolved.wordTimes[last]!.end
        // Extend to the next kept word if it plays straight on in the same segment.
        let nextIndex = max(a, b) + 1
        if nextIndex < resolved.keptWords.count,
           let lastSeg = resolved.segment(at: resolved.wordTimes[last]!.start),
           let nextStart = resolved.wordTimes[resolved.keptWords[nextIndex]]?.start,
           lastSeg.timeline.contains(nextStart) {
            end = nextStart
        }
        guard end > start else { throw EditError.nothingToCut }
        removeTimeline(TimeRange(start, end), from: &video, resolved: resolved)
    }

    /// Removes a stretch of timeline, trimming or splitting the segments it touches.
    static func removeTimeline(_ cut: TimeRange, from video: inout Video, resolved: ResolvedVideo) {
        removeTimeline([cut], from: &video, resolved: resolved)
    }

    /// Removes several stretches of timeline in one go (all in the times of `resolved`, not
    /// overlapping). One pass over the pieces, so tightening hundreds of gaps stays quick.
    static func removeTimeline(_ cuts: [TimeRange], from video: inout Video, resolved: ResolvedVideo) {
        let cuts = cuts.sorted { $0.start < $1.start }
        var newSpine: [Segment] = []
        var first = 0                  // the first cut that isn't wholly before this piece
        for placed in resolved.segments {
            while first < cuts.count && cuts[first].end <= placed.timeline.start { first += 1 }
            // What's left of the piece (it shrinks from the front as each cut is made), and
            // where that starts on the timeline.
            var piece: Segment? = placed.segment
            var pieceStart = placed.timeline.start
            var i = first
            while i < cuts.count, cuts[i].start < placed.timeline.end, let seg = piece {
                let cut = cuts[i]
                i += 1
                // Part before the cut.
                // (Timeline seconds are `rate` recording seconds each; a freeze frame keeps its
                // one frame and just gets shorter.)
                if cut.start > pieceStart {
                    var before = seg
                    if seg.hold != nil { before.hold = cut.start - pieceStart }
                    else { before.range.end = seg.range.start + (cut.start - pieceStart) * seg.rate }
                    newSpine.append(before)
                }
                if cut.end < placed.timeline.end {
                    // Part after the cut: a separate piece now, if something before it was kept.
                    var after = cut.start > pieceStart ? seg.continuation() : seg
                    let restStart = max(cut.end, pieceStart)
                    if seg.hold != nil { after.hold = placed.timeline.end - restStart }
                    else { after.range.start = seg.range.start + (restStart - pieceStart) * seg.rate }
                    piece = after
                    pieceStart = restStart
                } else {
                    // The rest of the piece is gone. If it began a scene, keep a zero-length
                    // marker so `tidy` passes the scene start on to whatever comes next.
                    if cut.start <= pieceStart, seg.startsScene || seg.joinsScene {
                        var marker = seg
                        marker.range.end = marker.range.start
                        newSpine.append(marker)
                    }
                    piece = nil
                }
            }
            if let piece { newSpine.append(piece) }
        }
        video.spine = tidy(newSpine)
    }

    /// Drops pieces too short to matter. A dropped piece that began a scene hands that (and
    /// its transition) to the next piece, so cutting the first words of a scene keeps the
    /// scene. If the next piece already begins a scene, there's nothing to hand on.
    static func tidy(_ spine: [Segment]) -> [Segment] {
        var out: [Segment] = []
        var pending: Segment?
        // Likewise a dropped piece that joined a scene across recordings (Join Scenes) hands
        // the join to the next piece of the same recording.
        var pendingJoin: Segment?
        for var seg in spine {
            if seg.range.duration <= 0.0005 || (seg.hold ?? 1) < 0.02 {
                if seg.startsScene, pending == nil { pending = seg }
                if seg.joinsScene, pendingJoin == nil { pendingJoin = seg }
                continue
            }
            if let p = pending, !seg.startsScene {
                seg.startsScene = true
                seg.transition = p.transition
            } else if let j = pendingJoin, !seg.startsScene, j.source == seg.source {
                seg.joinsScene = true
            }
            pending = nil
            pendingJoin = nil
            out.append(seg)
        }
        // The first piece never begins a scene (it's the start of the video).
        if !out.isEmpty { out[0].startsScene = false; out[0].joinsScene = false; out[0].transition = nil }
        return out
    }

    /// Puts a cut stretch of a source back (clicking a cut marker). It goes next to the segment
    /// of the same source that ends where it starts, and the pieces join up again.
    static func restore(in video: inout Video, source: SourceID, range: TimeRange) {
        // (A freeze frame is never extended: its one frame isn't the stretch around it.)
        if let i = video.spine.firstIndex(where: { $0.source == source && $0.hold == nil && abs($0.range.end - range.start) < 0.001 }) {
            video.spine[i].range.end = range.end
            // If the following piece continues straight on, merge it back in (undoing the split
            // the cut made), as long as it looks the same.
            let j = i + 1
            // A scene boundary (EDIT-007) stays, though.
            if j < video.spine.count, video.spine[j].source == source, !video.spine[j].startsScene,
               abs(video.spine[j].range.start - range.end) < 0.001, video.spine[j].hold == nil,
               video.spine[j].sameLook(as: video.spine[i]) {
                video.spine[i].range.end = video.spine[j].range.end
                video.spine.remove(at: j)
            }
        } else if let j = video.spine.firstIndex(where: { $0.source == source && $0.hold == nil && abs($0.range.start - range.end) < 0.001 }) {
            video.spine[j].range.start = range.start
        } else {
            // Nothing adjacent: insert before the first later piece of the same source, or at the end.
            let seg = Segment(source: source, range: range)
            let j = video.spine.firstIndex { $0.source == source && $0.range.start >= range.end } ?? video.spine.count
            video.spine.insert(seg, at: j)
        }
    }

    /// Splits the segment under the playhead into two identical pieces; the second begins a
    /// new scene (EDIT-007). On an existing cut, that piece becomes a scene start instead.
    static func split(in video: inout Video, project: Project, at time: Double) throws {
        let resolved = ResolvedVideo(project: project, video: video)
        guard time >= 0, time <= resolved.duration else { throw EditError.outsideVideo }
        // On (or within a frame of) a boundary between two pieces: mark it.
        if let placed = resolved.segments.first(where: { $0.index > 0 && abs($0.timeline.start - time) < 0.02 }) {
            video.spine[placed.index].startsScene = true
            return
        }
        guard let placed = resolved.segments.first(where: { $0.timeline.contains(time) }),
              time - placed.timeline.start > 0.02, placed.timeline.end - time > 0.02 else { return }
        var first = placed.segment
        var second = placed.segment
        second.id = SegmentID()
        second.startsScene = true
        second.transition = nil
        if placed.segment.hold != nil {
            // A freeze frame: two shorter holds of the same frame.
            first.hold = time - placed.timeline.start
            second.hold = placed.timeline.end - time
        } else {
            let sourceTime = placed.sourceTime(forTimeline: time)
            first.range.end = sourceTime
            second.range.start = sourceTime
        }
        video.spine.replaceSubrange(placed.index...placed.index, with: [first, second])
    }

    /// Puts a freeze frame in at `time`: the frame showing there, held for `duration` seconds,
    /// as part of the same scene (same zoom, colour, blur…). The piece is split there; at a
    /// piece's start the freeze goes before it, at the very end after it.
    static func insertFreeze(in video: inout Video, project: Project, at time: Double, duration: Double) throws {
        let resolved = ResolvedVideo(project: project, video: video)
        guard time >= 0, time <= resolved.duration + 0.001,
              let placed = resolved.segments.first(where: { $0.timeline.contains(time) }) ?? resolved.segments.last
        else { throw EditError.outsideVideo }
        var seg = placed.segment
        guard seg.hold == nil else {
            // On a freeze frame already: make it longer instead.
            video.spine[placed.index].hold = (seg.hold ?? 0) + duration
            makeRoom(in: &video, at: time, length: duration)
            return
        }
        let frame = 1 / max(1, project.source(seg.source)?.fps ?? 30)
        // The frame shown at `time` (the last whole frame when it's the very end).
        let at = min(placed.sourceTime(forTimeline: min(time, placed.timeline.end)), seg.range.end - frame)
        var freeze = seg.continuation()
        freeze.range = TimeRange(max(seg.range.start, at), max(seg.range.start, at) + frame)
        freeze.hold = duration
        freeze.speed = nil
        var pieces: [Segment]
        if time - placed.timeline.start < 0.02 {
            // At the piece's start: the freeze takes over its scene start and transition.
            freeze.startsScene = seg.startsScene
            freeze.joinsScene = seg.joinsScene
            freeze.transition = seg.transition
            seg.startsScene = false
            seg.joinsScene = false
            seg.transition = nil
            pieces = [freeze, seg]
        } else if placed.timeline.end - time < 0.02 {
            pieces = [seg, freeze]
        } else {
            var first = seg, second = seg.continuation()
            first.range.end = placed.sourceTime(forTimeline: time)
            second.range.start = first.range.end
            pieces = [first, freeze, second]
        }
        video.spine.replaceSubrange(placed.index...placed.index, with: pieces)
        makeRoom(in: &video, at: time, length: duration)
    }

    /// Puts a blank scene in at `time` (EDIT-008): on a scene boundary it goes between the two
    /// scenes; elsewhere the scene is split there first. The scene after it keeps its
    /// transition, which now leads out of the blank scene.
    static func insertBlankScene(in video: inout Video, project: Project, blank: SourceID, at time: Double, duration: Double) throws {
        // A stretch from the middle of the blank hour, so a transition either side has
        // "picture" (black) beyond the cut to fade with.
        try insertScene(in: &video, project: project, segment: Segment(source: blank, range: TimeRange(60, 60 + duration)), at: time)
    }

    /// Puts `segment` in as a scene of its own at `time`: on a scene boundary it goes between
    /// the two scenes; elsewhere the scene there is split first. Everything after it on the
    /// layers moves later to make room (`makeRoom`).
    static func insertScene(in video: inout Video, project: Project, segment: Segment, at time: Double) throws {
        try putScene(in: &video, project: project, segment: segment, at: time)
        makeRoom(in: &video, at: time, length: segment.length)
    }

    /// Items and markers attached to words already move with the speech when a scene is put in
    /// before them; those at a fixed time (e.g. the first pieces of a voiceover, or a title
    /// placed by time) are moved here by the same `length`, so they stay with what they were
    /// over instead of the new scene sliding under them. A fixed start at or after `time`
    /// moves; a fixed end after it moves (so an item running across the insert point gets longer).
    static func makeRoom(in video: inout Video, at time: Double, length: Double) {
        guard length > 0 else { return }
        func moved(_ anchor: Anchor, includingAt: Bool) -> Anchor {
            guard case .absolute(let t) = anchor, t > time + 0.001 || (includingAt && t >= time - 0.001) else { return anchor }
            return .absolute(t + length)
        }
        for l in video.layers.indices {
            for i in video.layers[l].items.indices where video.layers[l].items[i].speechSync == nil {
                let item = video.layers[l].items[i]
                video.layers[l].items[i].start = moved(item.start, includingAt: true)
                video.layers[l].items[i].end = moved(item.end, includingAt: false)
            }
        }
        video.markers = video.markers.map { var m = $0; m.at = moved(m.at, includingAt: true); return m }
    }

    /// `insertScene` without moving what's on the layers.
    private static func putScene(in video: inout Video, project: Project, segment: Segment, at time: Double) throws {
        let resolved = ResolvedVideo(project: project, video: video)
        guard time >= 0, time <= resolved.duration + 0.001 else { throw EditError.outsideVideo }
        // Where it goes: before the piece starting at `time` (splitting one if needed).
        let index: Int
        if time >= resolved.duration - 0.02 {
            index = video.spine.count
        } else if let placed = resolved.segments.first(where: { abs($0.timeline.start - time) < 0.02 }) {
            index = placed.index
        } else {
            try split(in: &video, project: project, at: time)
            let after = ResolvedVideo(project: project, video: video)
            guard let placed = after.segments.first(where: { abs($0.timeline.start - time) < 0.02 }) else {
                throw EditError.outsideVideo
            }
            index = placed.index
        }
        var scene = segment
        scene.startsScene = index > 0
        scene.transition = nil
        video.spine.insert(scene, at: index)
        if index + 1 < video.spine.count { video.spine[index + 1].startsScene = true }
    }

    /// Several pieces as one new scene (see `EditOperation.insertScenes`). The first piece goes
    /// in like a dropped clip; the others follow it as they were (a piece that began a scene
    /// inside the copied scene still does).
    static func insertScenes(in video: inout Video, project: Project, pieces: [Segment], at time: Double,
                             transitionOut: Transition?) throws {
        let first = pieces[0]
        try putScene(in: &video, project: project, segment: first, at: time)
        makeRoom(in: &video, at: time, length: pieces.reduce(0) { $0 + $1.length })
        guard let i = video.spine.firstIndex(where: { $0.id == first.id }) else { throw EditError.unknownSegment }
        video.spine[i].transition = i > 0 ? first.transition : nil
        video.spine.insert(contentsOf: pieces.dropFirst(), at: i + 1)
        let after = i + pieces.count
        if after < video.spine.count {
            video.spine[after].startsScene = true
            if let transitionOut { video.spine[after].transition = transitionOut }
        }
    }

    /// Sets the sound level of a stretch of the timeline (AUD-001), e.g. muting a few seconds
    /// of a clip.
    static func setVolume(_ volume: Double?, over range: TimeRange, in video: inout Video, resolved: ResolvedVideo) {
        set(\.volume, to: volume == 1 ? nil : volume, over: range, in: &video, resolved: resolved)
    }

    /// Sets one setting (volume, zoom) on a stretch of the timeline only. Pieces are split at
    /// the stretch's edges (not new scenes: no gap on the timeline), and afterwards pieces that
    /// carry straight on with the same settings are joined again, so putting the setting back
    /// leaves the spine as it was.
    static func set<Value>(_ setting: WritableKeyPath<Segment, Value>, to value: Value, over range: TimeRange,
                           in video: inout Video, resolved: ResolvedVideo) {
        var spine: [Segment] = []
        for placed in resolved.segments {
            var seg = placed.segment
            let t = placed.timeline
            // Snap to the piece's own edges when within a couple of frames of them.
            let a = range.start - t.start < 0.04 ? t.start : range.start
            let b = t.end - range.end < 0.04 ? t.end : range.end
            guard a < t.end, b > t.start, b > a else { spine.append(seg); continue }
            // A freeze frame isn't split: it takes the setting whole (except a speed: it has none).
            if seg.hold != nil {
                if (setting as AnyKeyPath) != (\Segment.speed as AnyKeyPath) { seg[keyPath: setting] = value }
                spine.append(seg)
                continue
            }
            // (Timeline seconds are `rate` recording seconds each.)
            if a > t.start {                                 // before the stretch: unchanged
                var before = seg
                before.range.end = seg.range.start + (a - t.start) * seg.rate
                spine.append(before)
                seg = seg.continuation()
                seg.range.start = before.range.end
            }
            var inside = seg
            inside.range.end = seg.range.start + (b - max(a, t.start)) * seg.rate
            inside[keyPath: setting] = value
            spine.append(inside)
            if b < t.end {                                   // after the stretch: unchanged
                var after = seg.continuation()
                after.range.start = inside.range.end
                spine.append(after)
            }
        }
        video.spine = mergeContinuations(spine)
    }

    /// Joins pieces that carry straight on from one another (same recording, contiguous, same
    /// look, not a new scene): there's no reason for them to be separate.
    static func mergeContinuations(_ spine: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for seg in spine {
            if let last = out.last, !seg.startsScene, last.source == seg.source,
               abs(last.range.end - seg.range.start) < 0.0005, last.sameLook(as: seg) {
                out[out.count - 1].range.end = seg.range.end
            } else {
                out.append(seg)
            }
        }
        return out
    }

    /// Removes the scene boundary at piece `index` (the opposite of S). If the two pieces
    /// play straight on from one another, they become one piece again.
    static func join(in video: inout Video, at index: Int) {
        video.spine[index].startsScene = false
        video.spine[index].transition = nil
        // A different recording: it carries on the scene before it. Each take keeps its own
        // settings (copying them could mute a take joined to a muted intro); a scene setting
        // changed afterwards applies to the whole joined scene.
        if video.spine[index].source != video.spine[index - 1].source {
            video.spine[index].joinsScene = true
            return
        }
        let i = index - 1
        guard i >= 0, video.spine[i].source == video.spine[index].source,
              abs(video.spine[i].range.end - video.spine[index].range.start) < 0.001,
              video.spine[i].sameLook(as: video.spine[index]) else { return }
        video.spine[i].range.end = video.spine[index].range.end
        video.spine.remove(at: index)
    }
}

extension Video {
    /// Where a piece is in the spine, or `unknownSegment` if it isn't in this video.
    func spineIndex(of segment: SegmentID) throws -> Int {
        guard let i = spine.firstIndex(where: { $0.id == segment }) else { throw EditError.unknownSegment }
        return i
    }

    /// Sets one setting (zoom, blur, volume…) on every piece of the scene containing `segment`.
    mutating func setOnScene<Value>(of segment: SegmentID, _ setting: WritableKeyPath<Segment, Value>, _ value: Value) throws {
        for j in scene(containing: try spineIndex(of: segment)) { spine[j][keyPath: setting] = value }
    }
}

extension ColorAdjust {
    /// Kept within range; no adjustment at all is stored as nil.
    var storable: ColorAdjust? { clamped.isNeutral ? nil : clamped }
}

extension Blur {
    /// The strength kept within `Blur.radii`.
    var clamped: Blur { Blur(radius: min(Blur.radii.upperBound, max(Blur.radii.lowerBound, radius))) }
}
