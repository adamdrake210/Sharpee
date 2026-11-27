import AppKit
import EditorCore
import Observation

/// Sizes for the timeline body (tokens.json "layout.timeline"). The laptop set is used
/// normally; the external-display set when the pane is very wide.
struct TimelineMetrics {
    let rowHeaderWidth: CGFloat
    let rulerHeight: CGFloat
    let layerRow: CGFloat
    let sceneRow: CGFloat
    let audioRow: CGFloat
    let waveformHeight: CGFloat
    let clipLabelHeight: CGFloat
    let zoomMarkerHeight: CGFloat

    static let laptop = TimelineMetrics(rowHeaderWidth: 128, rulerHeight: 22, layerRow: 24, sceneRow: 64,
                                        audioRow: 22, waveformHeight: 18, clipLabelHeight: 16, zoomMarkerHeight: 12)
    static let external = TimelineMetrics(rowHeaderWidth: 168, rulerHeight: 24, layerRow: 30, sceneRow: 96,
                                          audioRow: 28, waveformHeight: 28, clipLabelHeight: 18, zoomMarkerHeight: 14)

    /// The external sizes kick in when the pane is about as wide as a 2560-px window *and* tall
    /// enough to show every row at those sizes; otherwise the compact laptop sizes are used.
    static func forSize(_ size: CGSize) -> TimelineMetrics {
        size.width >= 2000 && size.height >= 300 ? .external : .laptop
    }

    func height(of kind: TimelineData.RowKind) -> CGFloat {
        switch kind {
        case .layer: layerRow
        case .scene: sceneRow
        case .audio: audioRow
        }
    }
}

/// The timeline body (handoff §3.5): row headers, ruler, lanes with clips, the spine with
/// its markers, and the playhead. A custom AppKit view.
///
/// How it stays fast:
/// - Everything except the playhead is drawn in `draw(_:)` into the view's backing layer
///   (`wantsLayer` + `.onSetNeedsDisplay`), and only redrawn when the project, selection or
///   visible range changes. Drawing skips anything outside the visible time range, so the
///   cost depends on what's on screen, not on the video's length.
/// - The playhead is a separate tiny layer-backed subview. Moving it just changes its frame
///   (a cheap Core Animation update), so playback never redraws the timeline itself.
/// - Project-derived data (`TimelineData`) is rebuilt only when `editor.revision` changes.
final class TimelineView: NSView {
    let session: EditorSession
    let viewport: TimelineViewport

    /// Cached per project revision.
    private(set) var data = TimelineData()
    private var dataRevision = -1

    /// Vertical scroll of the rows (ruler stays put) when there are more rows than fit.
    var scrollY: CGFloat = 0

    /// Clips the playhead to the lanes (so it doesn't draw over the row headers).
    private let playheadClip = PassthroughView()
    private let playheadView = TimelinePlayheadView()

    private enum DragMode { case none, scrub }
    private var dragMode = DragMode.none

    /// Filmstrip frames, made on demand.
    let thumbnails = ThumbnailCache()
    /// Each recording's file (resolving a bookmark is slow, so only once per recording).
    private var mediaURLs: [SourceID: URL?] = [:]

    func mediaURL(_ source: SourceID) -> URL? {
        if let cached = mediaURLs[source] { return cached }
        let url = session.packageURL.flatMap { package in
            session.project.source(source).flatMap { MediaFiles.url(for: $0, package: package) }
        }
        mediaURLs[source] = url
        return url
    }

    init(session: EditorSession, viewport: TimelineViewport) {
        self.session = session
        self.viewport = viewport
        super.init(frame: .zero)
        // Layer-backed, and redraw only when we say so (not on every frame change).
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay

        playheadClip.wantsLayer = true
        playheadClip.clipsToBounds = true
        addSubview(playheadClip)
        playheadClip.addSubview(playheadView)

        thumbnails.onChange = { [weak self] in self?.needsDisplay = true }
        startObserving()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }   // y grows downwards, like the mockup's CSS
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Geometry

    var metrics: TimelineMetrics { .forSize(bounds.size) }
    var lanesX: CGFloat { metrics.rowHeaderWidth }
    var lanesWidth: CGFloat { max(1, bounds.width - lanesX) }
    var pixelsPerSecond: CGFloat { lanesWidth / CGFloat(viewport.visibleDuration) }

    func x(for time: Double) -> CGFloat { lanesX + CGFloat(time - viewport.visibleStart) * pixelsPerSecond }
    func time(for x: CGFloat) -> Double { viewport.visibleStart + Double((x - lanesX) / pixelsPerSecond) }

    /// Row rectangles across the full width (headers + lanes), after vertical scrolling.
    func rowRects() -> [NSRect] {
        let m = metrics
        var y = m.rulerHeight - scrollY
        return data.rows.map { row in
            let h = m.height(of: row.kind)
            defer { y += h }
            return NSRect(x: 0, y: y, width: bounds.width, height: h)
        }
    }

    var contentHeight: CGFloat { data.rows.reduce(metrics.rulerHeight) { $0 + metrics.height(of: $1.kind) } }

    private func clampScroll() {
        scrollY = min(max(0, scrollY), max(0, contentHeight - bounds.height))
    }

    // MARK: - Watching the session
    //
    // `withObservationTracking` runs a closure, remembers which @Observable properties it
    // read, and calls `onChange` once when any of them is about to change. We re-register
    // each time (on the next main-loop turn, once the new value is in place). Two separate
    // loops keep playback cheap: the playhead loop only moves the playhead view.

    private func startObserving() {
        track { view in
            // Reading these makes the closure depend on them.
            _ = view.session.editor.revision
            _ = view.session.selection
            _ = view.session.waveforms
            _ = view.viewport.visibleStart
            _ = view.viewport.visibleDuration
            view.contentDidChange()
        }
        track { view in
            _ = view.session.playhead
            _ = view.session.isPlaying
            view.playheadDidChange()
        }
        track { view in
            _ = view.session.focusedPane
            view.focusedPaneDidChange()
        }
    }

    private func track(_ body: @escaping @MainActor @Sendable (TimelineView) -> Void) {
        withObservationTracking {
            body(self)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track(body) }
        }
    }

    private func refreshDataIfNeeded() {
        let revision = session.editor.revision
        guard revision != dataRevision else { return }
        dataRevision = revision
        data = TimelineData(session: session)
        viewport.totalDuration = data.duration
    }

    private func contentDidChange() {
        refreshDataIfNeeded()
        viewport.clamp()
        needsDisplay = true
        positionPlayhead()
    }

    private func playheadDidChange() {
        // Auto-page: during playback, or when the playhead jumps off screen (a click in the
        // transcript, ⌥→…), scroll so it's visible. Not while scrubbing here.
        if dragMode != .scrub { viewport.reveal(session.playhead) }
        positionPlayhead()
    }

    private func focusedPaneDidChange() {
        // ⌃` moves keyboard focus here: make this view the first responder.
        if session.focusedPane == .timeline, let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    /// Clicking the timeline gives it keyboard focus (and the header's focus indication).
    /// Done on click rather than in `becomeFirstResponder`, because AppKit may make this view
    /// first responder on its own when the window opens, and that shouldn't steal focus
    /// from the transcript.
    private func takeFocus() {
        window?.makeFirstResponder(self)
        if session.focusedPane != .timeline { session.focusedPane = .timeline }
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        refreshDataIfNeeded()
        viewport.placeInitialRange(playhead: session.playhead)
        clampScroll()
        playheadClip.frame = NSRect(x: lanesX, y: 0, width: lanesWidth, height: bounds.height)
        positionPlayhead()
        needsDisplay = true
    }

    private func positionPlayhead() {
        let w = TimelinePlayheadView.width
        let px = x(for: session.playhead) - lanesX   // in the clip view's coordinates
        // Changing a layer-backed view's frame is a cheap Core Animation move. Turn off the
        // implicit animation so the playhead tracks exactly instead of easing behind.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            playheadView.frame = NSRect(x: (px - w / 2).rounded(), y: 0, width: w, height: bounds.height)
        }
        playheadView.handleHeight = metrics.rulerHeight
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Dynamic colours were resolved into the drawn layer contents, so redraw both.
        needsDisplay = true
        playheadView.needsDisplay = true
    }

    // MARK: - Hit testing helpers

    enum Hit {
        case header
        case ruler
        case clip(ItemID)
        case spine
        case empty
    }

    func hit(at p: NSPoint) -> Hit {
        if p.x < lanesX { return .header }
        if p.y < metrics.rulerHeight { return .ruler }
        let rects = rowRects()
        guard let i = rects.firstIndex(where: { $0.minY <= p.y && p.y < $0.maxY }) else { return .empty }
        let row = data.rows[i]
        if row.kind == .scene { return .spine }
        let t = time(for: p.x)
        let tolerance = Double(3 / pixelsPerSecond)
        // Later clips draw on top, so check them first.
        if let clip = row.clips.last(where: { $0.time.start - tolerance <= t && t <= max($0.time.end, $0.time.start + Double(3 / pixelsPerSecond)) + tolerance }) {
            return .clip(clip.item.id)
        }
        return .empty
    }

    /// With snapping on, a scrub lands on a nearby cut, gap edge or clip edge (within 6 pt).
    private func snapped(_ t: Double) -> Double {
        guard viewport.snapping else { return t }
        let reach = Double(6 / pixelsPerSecond)
        var best = t, bestDistance = reach
        func consider(_ c: Double) {
            let d = abs(c - t)
            if d < bestDistance { best = c; bestDistance = d }
        }
        data.cuts.forEach(consider)
        data.splits.forEach(consider)
        for g in data.gaps { consider(g.start); consider(g.end) }
        for r in data.runs { consider(r.time.start); consider(r.time.end) }
        for row in data.rows { for c in row.clips { consider(c.time.start); consider(c.time.end) } }
        return best
    }

    private func scrub(to p: NSPoint) {
        session.seek(to: snapped(time(for: min(max(p.x, lanesX), bounds.maxX))))
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        takeFocus()
        let p = convert(event.locationInWindow, from: nil)
        dragMode = .none
        switch hit(at: p) {
        case .header:
            break
        case .clip(let id):
            session.selection = .item(id)
            // Dragging clips to move them, and dragging the trim grips at their edges, would
            // start here (set a drag mode, then update the item's anchors in mouseDragged via
            // session.updateItem). Not built yet.
        case .ruler, .spine, .empty:
            dragMode = .scrub
            scrub(to: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragMode == .scrub else { return }
        let p = convert(event.locationInWindow, from: nil)
        // Dragging past either edge pans the view a little, so you can scrub beyond it.
        if p.x > bounds.maxX - 8 { viewport.visibleStart += viewport.visibleDuration * 0.02; viewport.clamp() }
        if p.x < lanesX + 8, viewport.visibleStart > 0 { viewport.visibleStart -= viewport.visibleDuration * 0.02; viewport.clamp() }
        scrub(to: p)
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
    }

    // MARK: - Scrolling and zooming

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        // A mouse wheel reports "lines"; a trackpad reports points.
        if !event.hasPreciseScrollingDeltas { dx *= 12; dy *= 12 }

        if event.modifierFlags.contains(.command) {
            // ⌘-scroll zooms around the pointer.
            let factor = exp(Double(-dy) * 0.01)
            viewport.zoom(to: viewport.visibleDuration * factor, keeping: time(for: max(p.x, lanesX)))
            return
        }
        if abs(dx) >= abs(dy) {
            pan(by: dx)
        } else if contentHeight > bounds.height + 0.5 {
            // More rows than fit: vertical scrolling moves the rows.
            scrollY -= dy
            clampScroll()
            needsDisplay = true
        } else {
            pan(by: dy)   // a plain mouse wheel pans the timeline
        }
    }

    private func pan(by points: CGFloat) {
        viewport.visibleStart -= Double(points / pixelsPerSecond)
        viewport.clamp()
    }

    /// Trackpad pinch.
    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let factor = 1 + Double(event.magnification)
        guard factor > 0.05 else { return }
        viewport.zoom(to: viewport.visibleDuration / factor, keeping: time(for: max(p.x, lanesX)))
    }

    // MARK: - Keyboard (handoff §8), when the timeline has focus

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let plain = flags.subtracting([.function, .numericPad]).isEmpty
        switch event.keyCode {
        case 49 where plain:                              // Space
            session.togglePlay()
            return
        case 51, 117:                                     // Delete, Forward Delete
            session.deleteSelection()
            return
        case 53:                                          // Escape
            session.selection = .none
            return
        case 123 where flags.contains(.option):           // ⌥←
            session.jumpToPreviousCutOrGap()
            return
        case 124 where flags.contains(.option):           // ⌥→
            session.jumpToNextCutOrGap()
            return
        default:
            break
        }
        if plain, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "j": session.skip(-5); return
            case "k": if session.isPlaying { session.togglePlay() }; return
            case "l": session.skip(5); return
            case "s": session.splitAtPlayhead(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

/// A view that never takes mouse clicks, so clicks fall through to the timeline beneath.
final class PassthroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The playhead: a 1.5 pt accent line with an 11×12 handle in the ruler. Its own small view,
/// so moving it during playback doesn't redraw the timeline.
final class TimelinePlayheadView: NSView {
    static let width: CGFloat = 12
    var handleHeight: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Theme.accent.setFill()
            let mid = bounds.midX
            NSRect(x: mid - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
            // Handle: 11×12, square at the top, rounded at the bottom (like the mockup).
            let handle = NSRect(x: mid - 5.5, y: 0, width: 11, height: 12)
            let path = NSBezierPath(roundedRect: handle, xRadius: 5.5, yRadius: 5.5)
            path.append(NSBezierPath(rect: NSRect(x: handle.minX, y: 0, width: 11, height: 6)))
            path.fill()
        }
    }
}
