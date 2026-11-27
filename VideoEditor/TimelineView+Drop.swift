import AppKit
import EditorCore

/// Dropping files onto the timeline, from the media library or from Finder (LIB-001).
///
/// - onto a **blank scene**: the file replaces it (e.g. the intro into an inserted scene);
/// - onto the **scene row** anywhere else: the file becomes a new scene there (at a scene
///   boundary if one is close, otherwise splitting the scene under the pointer);
/// - onto a **layer row** or the empty space: the file goes on a layer from that time
///   (that layer if it suits the file and has room, otherwise another or a new one).
///
/// While dragging, a marker shows where it will land.
extension TimelineView {
    func registerForMediaDrops() {
        registerForDraggedTypes([.fileURL])
    }

    /// Files on the pasteboard that the library can use.
    private func mediaURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { MediaLibrary.kind(of: $0) != nil }
    }

    /// What a drop at this point would do.
    func mediaDrop(at p: NSPoint) -> EditorSession.MediaDrop? {
        guard p.x >= lanesX, p.y >= metrics.rulerHeight else { return nil }
        let t = max(0, min(session.resolved.duration, time(for: p.x)))
        let rects = rowRects()
        guard let i = rects.firstIndex(where: { $0.minY <= p.y && p.y < $0.maxY }) else { return .layer(nil, at: t) }
        let row = data.rows[i]
        guard row.kind == .scene else { return .layer(row.layerID, at: t) }
        // Onto a blank scene: replace it.
        if let run = data.runs.first(where: { $0.isBlank && $0.time.contains(t) }), let first = run.segments.first {
            return .replaceScene(first.segment.id)
        }
        // Near a scene boundary (or either end of the video): go there.
        let edges = data.boundaries.map(\.time) + [0, session.resolved.duration]
        if let edge = edges.min(by: { abs(x(for: $0) - p.x) < abs(x(for: $1) - p.x) }), abs(x(for: edge) - p.x) < 14 {
            return .insertScene(at: edge)
        }
        // Otherwise between two words, so no word is cut in half.
        let word = data.words.min { abs($0.time.start - t) < abs($1.time.start - t) }
        return .insertScene(at: word.map { abs(x(for: $0.time.start) - p.x) < 20 ? $0.time.start : t } ?? t)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !mediaURLs(sender).isEmpty else { return [] }
        let drop = mediaDrop(at: convert(sender.draggingLocation, from: nil))
        if drop != pendingDrop { pendingDrop = drop; needsDisplay = true }
        return drop == nil ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        pendingDrop = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { pendingDrop = nil; needsDisplay = true }
        let urls = mediaURLs(sender)
        guard !urls.isEmpty, let drop = mediaDrop(at: convert(sender.draggingLocation, from: nil)) else { return false }
        session.dropMedia(urls, drop)
        return true
    }

    /// The marker for the drop in progress: a ring round a blank scene, a bar where a new
    /// scene goes, or a bar on the layer row (or at the top, for a new layer).
    func drawPendingDrop(rows: [NSRect]) {
        guard let drop = pendingDrop else { return }
        let sceneRow = data.rows.firstIndex { $0.kind == .scene }.map { rows[$0] }
        Theme.accent.setFill()
        Theme.accent.setStroke()
        let text: String
        let anchor: NSPoint
        switch drop {
        case .replaceScene(let id):
            guard let run = data.runs.first(where: { $0.segments.contains { $0.segment.id == id } }),
                  let row = sceneRow else { return }
            let r = NSRect(x: x(for: run.time.start) + 2, y: row.minY + 2,
                           width: x(for: run.time.end) - x(for: run.time.start) - 4, height: row.height - 4)
            let ring = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
            ring.lineWidth = 3
            ring.stroke()
            text = "Replace blank scene"
            anchor = NSPoint(x: r.minX + 6, y: r.minY + 22)
        case .insertScene(let t):
            guard let row = sceneRow else { return }
            NSBezierPath(roundedRect: NSRect(x: x(for: t) - 2, y: row.minY, width: 4, height: row.height),
                         xRadius: 2, yRadius: 2).fill()
            text = "New scene"
            anchor = NSPoint(x: x(for: t) + 6, y: row.minY + 22)
        case .layer(let id, let t):
            let row = id.flatMap { id in data.rows.firstIndex { $0.layerID == id } }.map { rows[$0] }
            let y = row?.minY ?? metrics.rulerHeight
            let h = row?.height ?? 4
            NSBezierPath(roundedRect: NSRect(x: x(for: t) - 1, y: y, width: max(60, 4), height: h),
                         xRadius: 3, yRadius: 3).fill()
            text = row == nil ? "New layer" : "On this layer"
            anchor = NSPoint(x: x(for: t) + 6, y: y + h + 2)
        }
        // A small label so it's clear what will happen.
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                    .foregroundColor: Theme.onAccent]
        let size = (text as NSString).size(withAttributes: attrs)
        let pill = NSRect(x: anchor.x, y: anchor.y, width: size.width + 12, height: size.height + 4)
        Theme.accent.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 6, y: pill.minY + 2), withAttributes: attrs)
    }
}
