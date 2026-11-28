import Foundation

/// Several layer items copied together (QUICK-001), e.g. a title and the sound effect under
/// it. Pasting puts them all back at a new time with the same timing between them, as one
/// edit, and the same fragment can be pasted again and again (QUICK-007). A combo (FLOW-001)
/// is a fragment saved with a name (design doc §4.4), so both share this code.
///
/// Captions aren't copied: they belong to the words they caption, not to a time.
public struct Fragment: Codable, Sendable, Hashable {
    /// One copied item.
    public struct Part: Codable, Sendable, Hashable {
        /// The item as it was (its look, text, volume…). Its id and anchors are replaced on paste.
        public var item: Item
        /// Seconds after the start of the fragment (the earliest item starts at 0).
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

    /// Back to front (the stacking order of their layers), then by time.
    public var parts: [Part]

    /// From the start of the first item to the end of the last.
    public var length: Double { parts.map { $0.start + $0.length }.max() ?? 0 }

    public init(parts: [Part]) { self.parts = parts }

    /// The fragment for some items of a video (captions are left out). Nil if none is left.
    public init?(items ids: some Collection<ItemID>, resolved: ResolvedVideo, project: Project) {
        let wanted = Set(ids)
        var found: [(part: Part, layer: Int, time: TimeRange)] = []
        for (l, layer) in resolved.video.layers.enumerated() {
            for item in layer.items where wanted.contains(item.id) {
                if case .captions = item.content { continue }
                guard let time = resolved.itemTimes[item.id] else { continue }
                var source: SourceMedia?
                if case .media(let id, _) = item.content { source = project.source(id) }
                found.append((Part(item: item, start: time.start, length: time.duration, layerID: layer.id,
                                   layerKind: layer.kind, layerName: layer.name, source: source), l, time))
            }
        }
        guard let first = found.map(\.time.start).min() else { return nil }
        found.sort { ($0.layer, $0.time.start) < ($1.layer, $1.time.start) }
        parts = found.map { var p = $0.part; p.start -= first; return p }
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

    /// The edit that pastes the fragment into a video, starting at `time`. With `range` (a
    /// selection), it's fitted to that stretch instead: the parts keep their places relative
    /// to it, and titles and images stretch to cover it.
    ///
    /// Each item is attached to the word spoken where it lands, like an item dropped there.
    /// Returns the operations and the new items' ids (empty if there's nothing to paste).
    public func pasteOperations(into project: Project, video videoID: VideoID, at time: Double,
                                fitting range: TimeRange? = nil, group: GroupID? = nil,
                                comboName: String? = nil) -> (ops: [EditOperation], items: [ItemID]) {
        guard let video = project.video(videoID), !parts.isEmpty else { return ([], []) }
        let resolved = ResolvedVideo(project: project, video: video)
        var ops: [EditOperation] = []
        var newItems: [ItemID] = []

        // What's already on each layer, plus what this paste adds as it goes.
        var layers = video.layers.map { (id: $0.id, kind: $0.kind, name: $0.name) }
        var taken: [LayerID: [TimeRange]] = [:]
        for layer in video.layers {
            taken[layer.id] = layer.items.compactMap { resolved.itemTimes[$0.id] }
        }
        func free(_ id: LayerID, _ span: TimeRange) -> Bool {
            !(taken[id] ?? []).contains { $0.overlaps(span) }
        }

        // The project's copy of each file (by id in the same project, else by path),
        // adding the file to the project if it isn't there.
        var sourceIDs: [SourceID: SourceID] = [:]
        func sourceID(for source: SourceMedia) -> SourceID {
            if let known = sourceIDs[source.id] { return known }
            let id: SourceID
            if project.source(source.id) != nil {
                id = source.id
            } else if let same = project.sources.first(where: { $0.location.path == source.location.path }) {
                id = same.id
            } else {
                ops.append(.addSource(source))
                id = source.id
            }
            sourceIDs[source.id] = id
            return id
        }

        // Fitting to a selection: the fragment's span is scaled onto the selection's.
        let scale = range.map { r in length > 0 ? r.duration / length : 1 } ?? 1
        let origin = range?.start ?? time

        for part in parts {
            let start = max(0, origin + part.start * scale)
            let length = range != nil && Self.stretches(part) ? part.length * scale : part.length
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
                ops.append(.addLayer(videoID, layer))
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
            ops.append(.insertItem(videoID, layerID, item))
            newItems.append(item.id)
        }
        return (ops, newItems)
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
