import Foundation

/// Several things copied together (QUICK-001): layer items, e.g. a title and the sound
/// effect under it, and whole scenes, e.g. an intro clip with its transitions in and out and
/// the music over it. Pasting puts them all back at a new time with the same timing between
/// them, as one edit, and the same fragment can be pasted again and again (QUICK-007). A
/// combo (FLOW-001) is a fragment saved with a name (design doc §4.4), so both share this code.
///
/// Captions aren't copied: they belong to the words they caption, not to a time.
public struct Fragment: Codable, Sendable, Hashable {
    /// One copied item.
    public struct Part: Codable, Sendable, Hashable {
        /// The item as it was (its look, text, volume…). Its id and anchors are replaced on paste.
        public var item: Item
        /// Seconds after the start of the fragment (the earliest thing starts at 0).
        public var start: Double
        public var length: Double
        /// The layer it was on: pasted back onto that layer when there's room, else onto
        /// another layer of the same kind, else onto a new one with this name.
        public var layerID: LayerID
        public var layerKind: LayerKind
        public var layerName: String
        /// The file a video, image or sound item plays, so it can be pasted into another
        /// project (which may not have that file yet).
        public var source: SourceMedia?
    }

    /// One copied scene: its pieces of recording, with their look (zoom, volume, Ken Burns),
    /// the transition into it (on its first piece) and the transition out of it.
    public struct ScenePart: Codable, Sendable, Hashable {
        public var pieces: [Segment]
        /// Seconds after the start of the fragment.
        public var start: Double
        public var length: Double
        /// How it changed into the scene after it (nil = a straight cut).
        public var transitionOut: Transition?
        /// The files its pieces play, for pasting into another project.
        public var sources: [SourceMedia]
    }

    /// Back to front (the stacking order of their layers), then by time.
    public var parts: [Part]
    /// In time order. Pasted one after another, as new scenes.
    public var scenes: [ScenePart] = []

    /// From the start of the first thing to the end of the last.
    public var length: Double {
        (parts.map { $0.start + $0.length } + scenes.map { $0.start + $0.length }).max() ?? 0
    }

    public var isEmpty: Bool { parts.isEmpty && scenes.isEmpty }

    public init(parts: [Part], scenes: [ScenePart] = []) { self.parts = parts; self.scenes = scenes }

    // Combos saved before scenes could be copied have no "scenes".
    private enum CodingKeys: String, CodingKey { case parts, scenes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parts = try c.decode([Part].self, forKey: .parts)
        scenes = try c.decodeIfPresent([ScenePart].self, forKey: .scenes) ?? []
    }

    /// The fragment for some items and scenes of a video (captions are left out). Scenes are
    /// given by the id of any of their pieces. Nil if nothing is left.
    public init?(items ids: some Collection<ItemID>, scenes sceneIDs: some Collection<SegmentID> = [SegmentID](),
                 resolved: ResolvedVideo, project: Project) {
        let wanted = Set(ids)
        var found: [(part: Part, layer: Int, time: TimeRange)] = []
        for (l, layer) in resolved.video.layers.enumerated() {
            for var item in layer.items where wanted.contains(item.id) {
                if case .captions = item.content { continue }
                // A copy of a screen share locked to speech isn't tied to that speech: unlock it.
                if item.speechSync != nil { item = Recordings.unlocked(item, resolved: resolved) }
                guard let time = resolved.itemTimes[item.id] else { continue }
                var source: SourceMedia?
                if case .media(let id, _) = item.content { source = project.source(id) }
                found.append((Part(item: item, start: time.start, length: time.duration, layerID: layer.id,
                                   layerKind: layer.kind, layerName: layer.name, source: source), l, time))
            }
        }

        // Each wanted scene once (two pieces of one scene are the same scene), in time order.
        let video = resolved.video
        var sceneRanges: [Range<Int>] = []
        for id in sceneIDs {
            guard let i = video.spine.firstIndex(where: { $0.id == id }) else { continue }
            let r = video.scene(containing: i)
            if !sceneRanges.contains(r) { sceneRanges.append(r) }
        }
        sceneRanges.sort { $0.lowerBound < $1.lowerBound }
        var foundScenes: [ScenePart] = []
        for r in sceneRanges {
            guard let first = r.first else { continue }
            let time = resolved.sceneTime(of: first)
            var pieces = Array(video.spine[r])
            pieces[0].startsScene = true
            if first == 0 { pieces[0].transition = nil }
            let next = r.upperBound < video.spine.count ? video.spine[r.upperBound] : nil
            let sources = Set(pieces.map(\.source)).compactMap { project.source($0) }
            foundScenes.append(ScenePart(pieces: pieces, start: time.start, length: time.duration,
                                         transitionOut: next?.transition, sources: sources))
        }

        // What's locked to a copied scene's footage (a take's camera, its computer sound) comes
        // along for just that stretch: each bit of it playing over the scene becomes a copy of
        // its own, unlocked (a pasted copy of footage is a repeat, which locked items don't
        // follow). Not for a locked item that was itself selected: that's copied whole above.
        for scene in foundScenes {
            let span = TimeRange(scene.start, scene.start + scene.length)
            for (l, layer) in video.layers.enumerated() {
                for item in layer.items where item.speechSync != nil && !wanted.contains(item.id) {
                    guard case .media(let id, _) = item.content else { continue }
                    for piece in resolved.lockedPieces[item.id] ?? [] {
                        let a = max(piece.timeline.start, span.start), b = min(piece.timeline.end, span.end)
                        guard b - a > 0.05 else { continue }
                        var bit = item
                        bit.id = ItemID()
                        bit.speechSync = nil
                        bit.content = .media(id, speechLocked: false)
                        let offset = piece.recordingStart + (a - piece.timeline.start)
                        bit.mediaOffset = offset > 0.001 ? offset : nil
                        bit.fadeIn = nil
                        bit.fadeOut = nil
                        found.append((Part(item: bit, start: a, length: b - a, layerID: layer.id, layerKind: layer.kind,
                                           layerName: layer.name, source: project.source(id)), l, TimeRange(a, b)))
                    }
                }
            }
        }

        let starts = found.map(\.time.start) + foundScenes.map(\.start)
        guard let first = starts.min() else { return nil }
        found.sort { ($0.layer, $0.time.start) < ($1.layer, $1.time.start) }
        parts = found.map { var p = $0.part; p.start -= first; return p }
        scenes = foundScenes.map { var s = $0; s.start -= first; return s }
    }

    /// Whether a part stretches when a fragment is fitted to a selection: things you look at
    /// for a while (titles, images). Videos and sounds keep their own length.
    public static func stretches(_ part: Part) -> Bool {
        switch part.item.content {
        case .title, .image: return true
        case .media: return part.source?.kind == .image
        case .sound, .captions: return false
        }
    }

    /// How close (in seconds) a scene boundary must be for pasted scenes to go there instead
    /// of splitting the scene at the playhead.
    public static let sceneSnap = 1.0

    /// What a paste adds.
    public struct Paste: Sendable {
        public var ops: [EditOperation] = []
        public var items: [ItemID] = []
        /// The first piece of each pasted scene.
        public var scenes: [SegmentID] = []
        /// Where the pasted things start (a nearby scene boundary when there are scenes).
        public var start: Double = 0
    }

    /// The edit that pastes the fragment into a video, starting at `time`. With `range` (a
    /// selection), it's fitted to that stretch instead: the parts keep their places relative
    /// to it, and titles and images stretch to cover it. (A fragment with scenes isn't
    /// stretched: it starts at the selection's start.)
    ///
    /// Scenes go in as new scenes, one after another: at a scene boundary within
    /// `sceneSnap` seconds, otherwise splitting the scene at `time`. Each item is attached to
    /// the word spoken where it lands, like an item dropped there.
    public func pasteOperations(into project: Project, video videoID: VideoID, at time: Double,
                                fitting range: TimeRange? = nil, group: GroupID? = nil,
                                comboName: String? = nil) -> Paste {
        guard let original = project.video(videoID), !isEmpty else { return Paste() }
        var paste = Paste()
        // A scratch copy of the project, with each operation applied as it's made, so items
        // are placed (and attached to words) in the video as it will be after the scenes go in.
        var scratch = project
        func add(_ op: EditOperation) {
            paste.ops.append(op)
            try? scratch.apply(op)
        }

        // The project's copy of each file (by id in the same project, else by path),
        // adding the file to the project if it isn't there.
        var sourceIDs: [SourceID: SourceID] = [:]
        func sourceID(for source: SourceMedia) -> SourceID {
            if let known = sourceIDs[source.id] { return known }
            let id: SourceID
            if scratch.source(source.id) != nil {
                id = source.id
            } else if let same = scratch.sources.first(where: { $0.location.path == source.location.path }) {
                id = same.id
            } else {
                add(.addSource(source))
                id = source.id
            }
            sourceIDs[source.id] = id
            return id
        }

        // Fitting to a selection: the fragment's span is scaled onto the selection's.
        let fit = scenes.isEmpty ? range : nil
        let scale = fit.map { r in length > 0 ? r.duration / length : 1 } ?? 1
        var origin = range?.start ?? time

        // 1. Scenes, at a nearby scene boundary if there is one.
        if !scenes.isEmpty {
            let resolved = ResolvedVideo(project: project, video: original)
            let boundaries = [0, resolved.duration] + resolved.segments.filter { original.startsScene($0.index) }.map(\.timeline.start)
            let t = min(max(0, origin), resolved.duration)
            if let near = boundaries.min(by: { abs($0 - t) < abs($1 - t) }), abs(near - t) <= Self.sceneSnap {
                origin = near
            } else {
                origin = t
            }
            var at = origin
            for scene in scenes {
                for s in scene.sources { _ = sourceID(for: s) }
                // New ids, so the same scene can be pasted again.
                let pieces = scene.pieces.map { piece -> Segment in
                    var p = piece
                    p.id = SegmentID()
                    p.source = sourceIDs[piece.source] ?? piece.source
                    // Footage the video already plays is a repeat: its words stay with the original.
                    if original.spine.contains(where: { $0.source == p.source && $0.isRepeat != true
                        && min($0.range.end, p.range.end) - max($0.range.start, p.range.start) > 0.05 }) {
                        p.isRepeat = true
                    }
                    return p
                }
                add(.insertScenes(videoID, pieces, at: at, transitionOut: scene.transitionOut))
                paste.scenes.append(pieces[0].id)
                at += scene.length
            }
        }
        paste.start = origin

        // 2. Items, onto layers with room.
        guard let video = scratch.video(videoID) else { return paste }
        let resolved = ResolvedVideo(project: scratch, video: video)
        var layers = video.layers.map { (id: $0.id, kind: $0.kind, name: $0.name) }
        var taken: [LayerID: [TimeRange]] = [:]
        for layer in video.layers {
            taken[layer.id] = layer.items.compactMap { resolved.itemTimes[$0.id] }
        }
        func free(_ id: LayerID, _ span: TimeRange) -> Bool {
            !(taken[id] ?? []).contains { $0.overlaps(span) }
        }

        for part in parts {
            let start = max(0, origin + part.start * scale)
            let length = fit != nil && Self.stretches(part) ? part.length * scale : part.length
            let span = TimeRange(start, start + length)

            // The layer it came from if it has room there, else one like it, else a new one
            // (added in front, so parts keep their stacking order).
            let layerID: LayerID
            if let same = layers.first(where: { $0.id == part.layerID && $0.kind == part.layerKind }), free(same.id, span) {
                layerID = same.id
            } else if let named = layers.last(where: { $0.kind == part.layerKind && $0.name == part.layerName && free($0.id, span) }) {
                layerID = named.id
            } else if let alike = layers.last(where: { $0.kind == part.layerKind && free($0.id, span) }) {
                layerID = alike.id
            } else {
                let layer = Layer(name: part.layerName, kind: part.layerKind)
                add(.addLayer(videoID, layer))
                layers.append((layer.id, layer.kind, layer.name))
                layerID = layer.id
            }
            taken[layerID, default: []].append(span)

            var item = part.item
            item.id = ItemID()
            item.start = resolved.anchor(at: start)
            item.end = switch item.start {
            case .word(let id, let edge, let offset): .word(id, edge: edge, offset: offset + length)
            case .absolute(let t): .absolute(t + length)
            }
            if case .media(_, let locked) = item.content, let source = part.source {
                item.content = .media(sourceID(for: source), speechLocked: locked)
            }
            item.groupID = group
            item.comboName = comboName
            add(.insertItem(videoID, layerID, item))
            paste.items.append(item.id)
        }
        return paste
    }
}

extension MediaLocation {
    /// The path stored in the location (relative to the project for collected and recorded files).
    public var path: String {
        switch self {
        case .referenced(let path, _): path
        case .collected(let p), .recorded(let p): p
        }
    }
}
