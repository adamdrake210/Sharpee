import AppKit
import AVFoundation
import EditorCore

/// Dropping media (from the library, or straight from Finder) onto the timeline (LIB-001).
/// Each drop is one undoable edit.
extension EditorSession {
    /// Where a dropped file goes.
    enum MediaDrop: Equatable {
        /// Onto a blank scene: the file takes its place.
        case replaceScene(SegmentID)
        /// Onto the scene row: a new scene at this time (between scenes, or splitting one).
        case insertScene(at: Double)
        /// Above the scenes (or onto an audio row): an item on a layer, starting here. With a
        /// layer, onto that layer if it suits the file and has room; otherwise a new layer.
        case layer(LayerID?, at: Double)
    }

    /// How long a still image lasts when dropped (OVL-010 will make this "to the end of the sentence").
    static let stillSeconds = 5.0

    func dropMedia(_ urls: [URL], _ drop: MediaDrop) {
        Task { await place(urls, drop) }
    }

    private func place(_ urls: [URL], _ drop: MediaDrop) async {
        var ops: [EditOperation] = []
        var project = self.project              // a scratch copy, to work out times as we go
        var drop = drop
        var time: Double = {
            switch drop {
            case .insertScene(let t), .layer(_, let t): t
            case .replaceScene(let id): resolved.segments.first { $0.segment.id == id }?.timeline.start ?? 0
            }
        }()
        for url in urls {
            guard let kind = MediaLibrary.kind(of: url) else { continue }
            // The same file used again in this project is the same source.
            let source: SourceMedia
            // (Matched by where its file is now, so a take in the project's recordings folder,
            // dragged from the sidebar, is found too and keeps its transcript.)
            // (A card's file added again finds its copy in the project.)
            if let existing = existingSource(for: url) ?? project.sources.first(where: { $0.location.path == url.path }) {
                source = existing
            } else {
                do { source = try await bringIn(url) } catch { lastError = error.localizedDescription; continue }
                ops.append(.addSource(source))
            }
            let length = kind == .image ? Self.stillSeconds : source.duration

            switch drop {
            case .replaceScene(let segment) where kind != .audio:
                ops.append(.replaceScene(videoID, segment, Segment(source: source.id, range: TimeRange(0, length))))
                drop = .insertScene(at: time + length)          // any further files follow it
            case .insertScene where kind != .audio, .replaceScene where kind != .audio:
                ops.append(.insertScene(videoID, Segment(source: source.id, range: TimeRange(0, length)), at: time))
            default:
                // On a layer (sounds always go on an audio layer).
                let key = kind == .audio ? nil : await MediaFiles.greenScreen(url, kind: kind)
                var target: LayerID?
                if case .layer(let id, _) = drop { target = id }
                ops += layerItemOps(source: source, kind: kind, at: time, length: length, chromaKey: key,
                                    preferred: target, project: &project)
            }
            if !project.sources.contains(where: { $0.id == source.id }) { project.sources.append(source) }
            time += length                       // several files go one after another
        }
        guard !ops.isEmpty else { return }
        let label = urls.count == 1 ? "Add \"\(urls[0].deletingPathExtension().lastPathComponent)\"" : "Add \(urls.count) files"
        perform(ops, label: label)
    }

    /// Sidebar ▸ right-click a file ▸ Add to Timeline: as a new scene at the playhead (the
    /// rest of the video moves later), or on a layer from the playhead. One undoable edit.
    func addToTimeline(_ source: SourceMedia, asScene: Bool) {
        guard let url = MediaFiles.url(for: source, package: packageURL) else {
            lastError = "Can't find the file for \"\(source.name)\". Is its drive connected?"
            return
        }
        dropMedia([url], asScene ? .insertScene(at: sceneInsertTime(near: playhead)) : .layer(nil, at: playhead))
    }

    /// Library ▸ right-click a file ▸ Insert into Timeline: as a new scene at the playhead, or
    /// on a layer from the playhead (B-roll over the speech). Sounds always go on a layer. One
    /// undoable edit, like dragging it there.
    func insertLibraryFile(_ url: URL, asScene: Bool) {
        let scene = asScene && MediaLibrary.kind(of: url) != .audio
        dropMedia([url], scene ? .insertScene(at: sceneInsertTime(near: playhead)) : .layer(nil, at: playhead))
    }

    /// Where a scene added "at the playhead" goes, so no word is cut in half: a scene
    /// boundary if one is within half a second, otherwise the start of the word being spoken.
    func sceneInsertTime(near t: Double) -> Double {
        let r = resolved
        let edges = r.segments.map(\.timeline.start) + [r.duration]
        if let edge = edges.min(by: { abs($0 - t) < abs($1 - t) }), abs(edge - t) < 0.5 { return edge }
        if let id = r.word(at: t), let word = r.wordTimes[id], word.contains(t) { return word.start }
        return min(max(0, t), r.duration)
    }

    /// Saves a dragged item edge. A video or sound whose start moved starts that much further
    /// into (or back towards the start of) its file, so the rest of it stays where it was:
    /// dragging the start of a music bed trims its beginning. (Images have no file time.)
    func moveItemEdge(_ item: Item, atStart: Bool, to anchor: Anchor, from original: TimeRange, newTime: TimeRange) {
        var item = item
        if atStart { item.start = anchor } else { item.end = anchor }
        if atStart, case .media(let id, _) = item.content, project.source(id)?.kind != .image {
            let offset = max(0, (item.mediaOffset ?? 0) + newTime.start - original.start)
            item.mediaOffset = offset < 0.001 ? nil : offset
        }
        updateItem(item, label: atStart ? "Change start of \(item.label)" : "Change end of \(item.label)")
    }

    /// Moves a whole item (music, a sound, an overlay, a title…) so it starts at `start`,
    /// keeping its length. Like a drop, it's attached to the word spoken there, so it still
    /// follows the speech when earlier parts are cut; an item that wasn't attached to speech
    /// (a music bed from 0:00) stays at a fixed time.
    func moveItem(_ item: Item, from original: TimeRange, toStart start: Double) {
        updateItem(moved(item, from: original, toStart: start), label: "Move \(item.label)")
    }

    /// Moves several items by the same number of seconds, as one edit (dragging one of
    /// several selected items). None goes before 0:00.
    func moveItems(_ items: [(item: Item, original: TimeRange)], by seconds: Double) {
        guard let earliest = items.map(\.original.start).min() else { return }
        let delta = max(seconds, -earliest)
        let ops = items.map { EditOperation.updateItem(videoID, moved($0.item, from: $0.original, toStart: $0.original.start + delta)) }
        perform(ops, label: "Move \(items.count) items")
    }

    /// The item moved so it starts at `start`, keeping its length (see `moveItem`).
    private func moved(_ item: Item, from original: TimeRange, toStart start: Double) -> Item {
        let start = max(0, start)
        let length = original.duration
        var item = item
        item.start = resolved.anchor(at: start, keepingKindOf: item.start)
        item.end = item.start.shifted(by: length)
        return item
    }

    /// An item for a dropped file on a suitable layer with room for it, or on a new layer.
    /// `layerKind`: the kind of layer to use, instead of judging it from the file (a searched
    /// song goes on a music layer even if it's short).
    func layerItemOps(source: SourceMedia, kind: MediaLibrary.Kind, at time: Double, length: Double,
                              chromaKey: ChromaKey?, preferred: LayerID?, project: inout Project,
                              layerKind forcedKind: LayerKind? = nil) -> [EditOperation] {
        let layerKind = forcedKind ?? Self.layerKind(for: kind, length: length)
        let span = TimeRange(time, time + length)
        let video = project.video(videoID) ?? self.video
        let resolved = ResolvedVideo(project: project, video: video)
        func fits(_ layer: Layer) -> Bool {
            let visual = !layerKind.isAudio
            guard visual ? !layer.kind.isAudio && layer.kind != .caption : layer.kind.isAudio else { return false }
            return !layer.items.contains { item in resolved.itemTimes[item.id].map { $0.overlaps(span) } ?? false }
        }
        var ops: [EditOperation] = []
        var layerID: LayerID
        if let preferred, let layer = video.layer(preferred), fits(layer) {
            layerID = layer.id
        } else if let layer = video.layers.last(where: { $0.kind == layerKind && fits($0) }) {
            layerID = layer.id
        } else {
            let layer = Layer(name: Self.newLayerName(layerKind), kind: layerKind)
            layerID = layer.id
            ops.append(.addLayer(videoID, layer))
            if let v = project.videos.firstIndex(where: { $0.id == videoID }) { project.videos[v].layers.append(layer) }
        }

        // Anchored to the word being spoken there, so it moves with the speech when earlier
        // parts are cut; it keeps its own length.
        let start = resolved.anchor(at: time)
        let end = start.shifted(by: length)
        var item = Item(start: start, end: end, content: .media(source.id, speechLocked: false),
                        transform: Self.defaultTransform(source, kind: kind, canvas: video.canvas))
        item.chromaKey = chromaKey
        // Music turns itself down while you speak (it can be switched off in the inspector).
        if layerKind == .music { item.duck = AudioEnvelope.defaultDuck }
        ops.append(.insertItem(videoID, layerID, item))
        if let v = project.videos.firstIndex(where: { $0.id == videoID }),
           let l = project.videos[v].layers.firstIndex(where: { $0.id == layerID }) {
            project.videos[v].layers[l].items.append(item)
        }
        return ops
    }

    /// Videos fill the frame (an overlay filmed on green fills it too, with the green keyed
    /// out). Images start small and centred (OVL-012), keeping their shape.
    static func defaultTransform(_ source: SourceMedia, kind: MediaLibrary.Kind, canvas: Canvas) -> Transform {
        guard kind == .image, source.pixelWidth > 0, source.pixelHeight > 0 else { return Transform(x: 0, y: 0, scale: 1) }
        let scale = 0.4
        // The image's height as a fraction of the frame's height.
        let heightFraction = scale * Double(source.pixelHeight) / Double(source.pixelWidth)
            * Double(canvas.width) / Double(canvas.height)
        return Transform(x: (1 - scale) / 2, y: (1 - heightFraction) / 2, scale: scale)
    }
}

extension ResolvedVideo {
    /// Every source the video shows or plays: its scenes and the media on its layers.
    var usedSources: Set<SourceID> {
        var ids = Set(segments.map(\.segment.source))
        for layer in video.layers {
            for item in layer.items { if case .media(let id, _) = item.content { ids.insert(id) } }
        }
        return ids
    }
}

extension MediaFiles {
    /// Whether a video or image was made on a green screen: its four corners are all
    /// clearly green. Used to switch green-screen removal on by itself (FX-003).
    static func greenScreen(_ url: URL, kind: MediaLibrary.Kind) async -> ChromaKey? {
        var image: CGImage?
        if kind == .image {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) { image = CGImageSourceCreateImageAtIndex(src, 0, nil) }
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.maximumSize = CGSize(width: 160, height: 160)
            image = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        }
        guard let image else { return nil }
        // Draw it small into a known pixel format and read the corners.
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let corners = [(1, 1), (w - 2, 1), (1, h - 2), (w - 2, h - 2)]
        let green = corners.filter { x, y in
            let i = (y * w + x) * 4
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2]), a = Int(pixels[i + 3])
            return a > 200 && g > 100 && g > r + 50 && g > b + 50
        }
        return green.count == 4 ? .green : nil
    }
}

extension EditorSession {
    /// The other videos on layers showing the same recording as `item`, e.g. the other pieces
    /// of a take that was split, so one click can blur them all.
    func otherPieces(of item: Item) -> [Item] {
        guard case .media(let id, _) = item.content else { return [] }
        return video.layers.flatMap(\.items).filter { other in
            guard other.id != item.id, case .media(let otherID, _) = other.content else { return false }
            return otherID == id
        }
    }

    /// The same background blur on `item` and every other piece of its recording. One undo step.
    func setBlur(_ blur: Blur?, onEveryPieceOf item: Item) {
        let ops = ([item] + otherPieces(of: item)).map { piece -> EditOperation in
            var copy = piece
            copy.blur = blur
            return .updateItem(videoID, copy)
        }
        perform(ops, label: blur == nil ? "Remove background blur" : "Blur background")
    }

    /// Off: pins the item to its current times. On: attaches it to the words there now, so it
    /// moves with the speech when earlier parts are cut. One undo step.
    func setMoveWithSpeech(_ item: Item, _ on: Bool) {
        let range = resolved.itemTimes[item.id] ?? TimeRange(0, 0)
        var changed = item
        changed.start = on ? resolved.anchor(at: range.start) : .absolute(range.start)
        changed.end = on ? resolved.anchor(at: range.end) : .absolute(range.end)
        updateItem(changed, label: on ? "Move with speech" : "Pin to time")
    }
}

extension EditorSession {
    /// The kind of layer a library file goes on: short sounds and longer music go on
    /// different layers (music gets lowered under speech).
    static func layerKind(for kind: MediaLibrary.Kind, length: Double) -> LayerKind {
        switch kind {
        case .video: .video
        case .image: .image
        case .audio: length < 15 ? .sound : .music
        }
    }

    /// The name of a new layer for media of that kind.
    static func newLayerName(_ kind: LayerKind) -> String {
        switch kind {
        case .video: "Video overlays"
        case .image: "Images"
        case .music: "Music"
        default: "Sounds"
        }
    }
}
