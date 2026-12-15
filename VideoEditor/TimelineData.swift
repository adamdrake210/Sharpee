import Foundation
import EditorCore

/// Everything the timeline draws, worked out once per project revision from the session's
/// resolved video and script tokens. Keeping this separate from the view means the drawing
/// code only loops over ready-made arrays, and nothing here is recomputed while the playhead
/// moves or the view pans.
struct TimelineData {
    /// A title, caption, image, sound… placed on the timeline.
    struct Clip {
        let item: Item
        let time: TimeRange
        let label: String
        /// Draw the link icon (speech-locked media, or an anchored item when selected).
        let speechLocked: Bool
        let anchoredToWord: Bool
        /// A take's camera or computer sound locked to it is drawn as one clip per part that
        /// still plays (cutting the take cuts them too); this is where in its file the part starts.
        var filePosition: Double? = nil
    }

    enum RowKind: Equatable {
        case layer(LayerKind)
        case scene
        case audio(LayerKind)
    }

    /// One row of the timeline, top to bottom.
    struct Row {
        let layerID: LayerID?
        let name: String
        /// "5", "1" (Scene), "A1"…
        let number: String
        let kind: RowKind
        let clips: [Clip]

        var layerKind: LayerKind? {
            switch kind {
            case .layer(let k), .audio(let k): k
            case .scene: nil
            }
        }
    }

    /// One scene: consecutive spine segments up to the next scene boundary (a split or a
    /// change of recording), drawn as one clip with a gap before the next (EDIT-007).
    struct SpineRun {
        let source: SourceID
        let name: String
        /// 0 for a blank scene.
        let recordingNumber: Int
        /// An inserted blank scene (EDIT-008): no frames to show.
        let isBlank: Bool
        let time: TimeRange
        let segments: [ResolvedVideo.PlacedSegment]
        /// Join Scenes across recordings: this run carries on the scene before it (or the next
        /// run carries on this one), so there's no gap at that end.
        var joinsPrevious = false
        var joinsNext = false
    }

    /// Where one scene meets the next: the transition button sits here (OVL-003).
    struct SceneBoundary {
        let time: Double
        /// The first piece of the incoming scene, which holds the transition.
        let segment: SegmentID
        let transition: Transition?
        /// The fade as it will play (may be shorter than asked for; nil = no fade possible).
        let window: TimeRange?
    }

    var rows: [Row] = []
    var runs: [SpineRun] = []
    var boundaries: [SceneBoundary] = []
    /// Timeline times of cut markers (words removed between two pieces of one recording).
    var cuts: [Double] = []
    /// Pauses shown as gap pills in the transcript; hatched on the spine.
    var gaps: [TimeRange] = []
    /// The word before each gap (same order as `gaps`), so clicking a gap can select it.
    var gapWords: [WordID] = []
    /// Spine stretches with a zoom.
    var zooms: [(time: TimeRange, amount: Double)] = []
    /// Stretches of the recording's sound at another level (muted, 50%…), merged.
    var volumes: [(time: TimeRange, level: Double)] = []
    /// Sped-up, slowed and frozen stretches, with their label ("2×", "Freeze 2.0 s").
    var speeds: [(time: TimeRange, label: String)] = []
    /// Kept words on the timeline, in play order, for the words strip under the filmstrip.
    var words: [(time: TimeRange, text: String)] = []
    /// Word ranges in *source* time per recording, sorted. Drives the fake waveform.
    var speech: [SourceID: [TimeRange]] = [:]
    /// How far the timeline scrolls: the video, or further if a layer item (e.g. a voiceover
    /// that runs on past the last scene) ends later, so its end can still be reached and trimmed.
    var duration: Double = 0
    /// Where the video ends. Anything on a layer after it isn't in the video (it's shaded).
    var videoEnd: Double = 0
    /// When someone speaks on the timeline, for music that turns down under speech (only
    /// worked out when some item does).
    var talking: [TimeRange] = []

    init() {}

    init(session: EditorSession) {
        let resolved = session.resolved
        let tokens = session.scriptTokens
        let project = session.project
        let video = session.video
        videoEnd = resolved.duration
        duration = max(resolved.duration, resolved.itemTimes.values.map(\.end).max() ?? 0)
        if video.layers.contains(where: { $0.items.contains { $0.duck != nil } }) {
            talking = AudioEnvelope.speech(resolved)
        }

        // MARK: Rows. Visual layers front→back, then the scene, then audio.
        let visual = video.layers.filter { !$0.kind.isAudio }
        let audio = video.layers.filter { $0.kind.isAudio }
        func clips(_ layer: Layer) -> [Clip] {
            layer.items.flatMap { item -> [Clip] in
                guard let t = resolved.itemTimes[item.id] else { return [] }
                let label = Self.label(for: item, project: project)
                let anchored = !item.start.isAbsolute
                if let pieces = resolved.lockedPieces[item.id], !pieces.isEmpty {
                    return pieces.map { piece in
                        // (The link icon: it follows its take.)
                        Clip(item: item, time: piece.timeline, label: label, speechLocked: true,
                             anchoredToWord: anchored, filePosition: piece.recordingStart)
                    }
                }
                return [Clip(item: item, time: t, label: label, speechLocked: Self.isSpeechLocked(item), anchoredToWord: anchored)]
            }
            .sorted { $0.time.start < $1.time.start }
        }
        // Layer numbers: 1 = Scene, then 2, 3… from back to front (as in the mockup).
        for (i, layer) in visual.enumerated().reversed() {
            rows.append(Row(layerID: layer.id, name: layer.name, number: "\(i + 2)",
                            kind: .layer(layer.kind), clips: clips(layer)))
        }
        rows.append(Row(layerID: nil, name: "Scene", number: "1", kind: .scene, clips: []))
        for (i, layer) in audio.enumerated() {
            rows.append(Row(layerID: layer.id, name: layer.name, number: "A\(i + 1)",
                            kind: .audio(layer.kind), clips: clips(layer)))
        }

        // MARK: Scenes, their boundaries, and zooms.
        var numbers: [SourceID: Int] = [:]
        var current: [ResolvedVideo.PlacedSegment] = []
        var pendingJoin = false
        func closeRun() {
            guard let first = current.first, let last = current.last else { return }
            let source = first.segment.source
            let isBlank = project.source(source)?.isBlank == true
            // Only recordings are numbered ("Recording 2"), not still images such as an end card.
            if numbers[source] == nil, !isBlank, project.source(source)?.kind != .image { numbers[source] = numbers.count + 1 }
            runs.append(SpineRun(source: source, name: isBlank ? "Blank scene" : project.source(source)?.name ?? "Recording",
                                 recordingNumber: numbers[source] ?? 0, isBlank: isBlank,
                                 time: TimeRange(first.timeline.start, last.timeline.end), segments: current,
                                 joinsPrevious: pendingJoin))
            current = []
            pendingJoin = false
        }
        for placed in resolved.segments {
            // One run per recording, so its filmstrip and waveform come from the right file;
            // a joined scene from two takes is two runs that touch (no gap between them).
            if !video.startsScene(placed.index), let prev = current.last, prev.segment.source != placed.segment.source {
                closeRun()
                runs[runs.count - 1].joinsNext = true
                pendingJoin = true
            }
            if video.startsScene(placed.index) {
                closeRun()
                boundaries.append(SceneBoundary(
                    time: placed.timeline.start, segment: placed.segment.id, transition: placed.segment.transition,
                    window: resolved.transitions.first { $0.index == placed.index }?.window))
            }
            current.append(placed)
            if let v = placed.segment.volume {
                if let last = volumes.last, last.level == v, abs(last.time.end - placed.timeline.start) < 0.001 {
                    volumes[volumes.count - 1].time = TimeRange(last.time.start, placed.timeline.end)
                } else {
                    volumes.append((placed.timeline, v))
                }
            }
            if let hold = placed.segment.hold {
                speeds.append((placed.timeline, String(format: "Freeze %.1f s", hold)))
            } else if let speed = placed.segment.speed {
                let label = "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
                if let last = speeds.last, last.label == label, abs(last.time.end - placed.timeline.start) < 0.001 {
                    speeds[speeds.count - 1].time = TimeRange(last.time.start, placed.timeline.end)
                } else {
                    speeds.append((placed.timeline, label))
                }
            }
            if let z = placed.segment.zoom {
                // One marker per zoomed scene: a piece that carries on the same scene extends it.
                if !video.startsScene(placed.index), placed.index > 0, let last = zooms.last,
                   abs(last.time.end - placed.timeline.start) < 0.001 {
                    zooms[zooms.count - 1].time = TimeRange(last.time.start, placed.timeline.end)
                } else {
                    zooms.append((placed.timeline, z.amount))
                }
            }
        }
        closeRun()

        // MARK: Cuts and gaps, from the same script tokens the transcript uses, so the
        // counts always agree with the transcript's cut markers and gap pills.
        (cuts, gaps) = Self.cutsAndGaps(resolved: resolved, tokens: tokens)
        for token in tokens {
            if case .word(_, let text, let time) = token { words.append((time, text)) }
            if case .gap(let afterWord, _) = token, resolved.wordTimes[afterWord] != nil { gapWords.append(afterWord) }
        }

        // MARK: Speech ranges for the waveform.
        for t in project.transcripts {
            speech[t.source] = t.words.map(\.range).sorted { $0.start < $1.start }
        }
    }

    /// Cut-marker positions and gap ranges on the timeline.
    static func cutsAndGaps(resolved: ResolvedVideo, tokens: [ScriptToken]) -> (cuts: [Double], gaps: [TimeRange]) {
        var cuts: [Double] = [], gaps: [TimeRange] = []
        for token in tokens {
            switch token {
            case .cut(let marker):
                if let t = position(of: marker, resolved: resolved) { cuts.append(t) }
            case .gap(let afterWord, let duration):
                if let w = resolved.wordTimes[afterWord] { gaps.append(TimeRange(w.end, w.end + duration)) }
            default:
                break
            }
        }
        return (cuts, gaps)
    }

    /// Where a cut marker sits on the timeline: where the piece after the removed words begins.
    static func position(of marker: CutMarker, resolved: ResolvedVideo) -> Double? {
        resolved.segments.first(where: {
            $0.segment.source == marker.source && $0.segment.hold == nil && abs($0.segment.range.start - marker.range.end) < 0.001
        })?.timeline.start
    }

    /// The cut marker closest to `time`, if one is within `tolerance` seconds (right-click on
    /// the orange line in the timeline: Restore).
    static func cutMarker(near time: Double, tolerance: Double, resolved: ResolvedVideo,
                          tokens: [ScriptToken]) -> CutMarker? {
        var best: (marker: CutMarker, distance: Double)?
        for case .cut(let marker) in tokens {
            guard let t = position(of: marker, resolved: resolved) else { continue }
            let d = abs(t - time)
            if d <= tolerance, d < (best?.distance ?? .infinity) { best = (marker, d) }
        }
        return best?.marker
    }

    /// The clip label as in the mockup: captions show their style, screen recordings their
    /// file name.
    static func label(for item: Item, project: Project) -> String {
        switch item.content {
        case .captions(let c):
            // "Clean white · “So today we're going…”": the style and the first few words.
            var label = c.translateTo.map { "\($0.name) · \(c.style.name)" } ?? c.style.name
            if case .word(let id, _, _) = item.start, let (_, source) = project.word(id),
               let words = project.transcript(for: source)?.words,
               let i = words.firstIndex(where: { $0.id == id }) {
                label += " · “" + words[i..<min(words.count, i + 6)].map(\.text).joined(separator: " ") + "…”"
            }
            if !c.onVideo { label += " · file only" }
            return label
        case .media(let source, let locked):
            let name = project.source(source)?.name ?? "Media"
            return locked ? "\(name) · speech-locked" : name
        default:
            return item.label
        }
    }

    static func isSpeechLocked(_ item: Item) -> Bool {
        if case .media(_, let locked) = item.content { return locked }
        return false
    }

    var sceneRowIndex: Int { rows.firstIndex { $0.kind == .scene } ?? 0 }
}
