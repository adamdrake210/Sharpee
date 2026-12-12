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
    /// The strip of spoken words between the filmstrip and the waveform.
    let wordsHeight: CGFloat
    let clipLabelHeight: CGFloat
    let zoomMarkerHeight: CGFloat

    // The scene row is taller than the mockup's, with a bigger waveform and a words strip
    // (Adam's feedback, modelled on Descript), so pauses and speech are easy to see.
    static let laptop = TimelineMetrics(rowHeaderWidth: 128, rulerHeight: 22, layerRow: 24, sceneRow: 104,
                                        audioRow: 46, waveformHeight: 32, wordsHeight: 15,
                                        clipLabelHeight: 16, zoomMarkerHeight: 12)
    static let external = TimelineMetrics(rowHeaderWidth: 168, rulerHeight: 24, layerRow: 30, sceneRow: 144,
                                          audioRow: 62, waveformHeight: 46, wordsHeight: 17,
                                          clipLabelHeight: 18, zoomMarkerHeight: 14)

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
/// - Project-derived data (`TimelineData`) is rebuilt only when the project or the shown
///   video changes (`session.contentKey`).
final class TimelineView: NSView {
    let session: EditorSession
    let viewport: TimelineViewport

    /// Cached per project revision and video.
    private(set) var data = TimelineData()
    private var dataKey: EditorSession.ContentKey?

    /// Vertical scroll of the rows (ruler stays put) when there are more rows than fit.
    var scrollY: CGFloat = 0

    /// Clips the playhead to the lanes (so it doesn't draw over the row headers).
    private let playheadClip = PassthroughView()
    private let playheadView = TimelinePlayheadView()

    /// What a mouse drag is doing.
    private enum DragMode {
        case none
        /// Ruler or empty rows: move the playhead.
        case scrub
        /// Scene row: drag out a range from `anchor` (timeline seconds).
        case select(anchor: Double, dragged: Bool)
        /// Dragging the start or end edge of a clip (spine segment).
        case trim(Trim)
        /// Dragging the start or end edge of a layer item (captions, title…) to cover more or
        /// fewer words.
        case resizeItem(ItemResize)
        /// Dragging a whole layer item (music, a title…) left or right.
        case moveItem(ItemMove)
        /// Dragging a sound's fade handle: how long it fades in or out.
        case fade(FadeDrag)
    }
    struct FadeDrag {
        let item: Item
        let atStart: Bool
        let time: TimeRange
        var seconds: Double
    }
    /// While dragging a fade handle: the item with its new fade, drawn instead of the old one.
    private(set) var fadePreview: Item?
    struct ItemMove {
        let item: Item
        let original: TimeRange
        /// The other selected items, which move along by the same amount.
        var others: [(item: Item, original: TimeRange)] = []
        /// The timeline time where the mouse went down.
        let grab: Double
        var start: Double
        /// False until the mouse has moved a few points (a plain click only selects).
        var dragged = false
        /// The item was already the only selected one: a plain click deselects it.
        var wasSelected = false
    }
    struct ItemResize {
        let item: Item
        let atStart: Bool
        let original: TimeRange
        /// The new edge: a word (snapped) or, with no words nearby, a plain time.
        var anchor: Anchor
        var time: TimeRange
    }
    /// Items being resized or moved: where they'd go (and, for a trimmed start, how far into
    /// their file they'd start).
    private(set) var itemPreviews: [ItemID: (time: TimeRange, mediaOffset: Double?)] = [:]
    /// The playhead time at the last update, to tell playback (small steps) from jumps.
    private var lastPlayhead: Double = 0
    private var wasPlaying = false
    struct Trim {
        let segment: ResolvedVideo.PlacedSegment
        let atStart: Bool
        let sourceDuration: Double
        var newRange: TimeRange
    }
    private var dragMode = DragMode.none

    /// The scene boundary whose transition button is under the pointer.
    var hoveredBoundary: SegmentID? {
        didSet { if hoveredBoundary != oldValue { needsDisplay = true } }
    }
    /// The scene boundary whose "+" (Insert scene) is under the pointer.
    var hoveredInsert: SegmentID? {
        didSet { if hoveredInsert != oldValue { needsDisplay = true } }
    }
    /// Where files being dragged over the timeline would land.
    var pendingDrop: EditorSession.MediaDrop?
    /// The open "Edit transition" popover.
    var transitionPopover: NSPopover?

    /// While trimming: where the edge is, and the stretch that will be removed (or added back).
    private(set) var trimPreview: (edge: Double, removed: TimeRange, adding: Bool)?
    private var trackingArea: NSTrackingArea?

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
        #if DEBUG
        // -testDragItemEnd "Vanoce|1.5": after opening, drags the end of the first item whose
        // label starts with "Vanoce" 1.5 s to the left, through the same code as the mouse.
        if let spec = UserDefaults.app.string(forKey: "testDragItemEnd")?.split(separator: "|"), spec.count == 2,
           let seconds = Double(spec[1]) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                self?.testDragEnd(label: String(spec[0]), by: seconds)
            }
        }
        #endif

        thumbnails.onChange = { [weak self] in self?.needsDisplay = true }
        registerForMediaDrops()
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
            _ = view.session.contentKey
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

    func refreshDataIfNeeded() {
        let key = session.contentKey
        guard key != dataKey else { return }
        dataKey = key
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
        // Auto-page, so the playhead stays in view:
        // - during playback, when it runs off the right edge of what's showing;
        // - when it jumps (a click in the transcript, ⌥→…).
        // Not when you've zoomed or scrolled away from it yourself (e.g. ⌘-scroll to zoom in
        // where the pointer is while playing): then the view stays where you put it. And not
        // while scrubbing here.
        let t = session.playhead
        let previous = lastPlayhead
        lastPlayhead = t
        if case .scrub = dragMode { positionPlayhead(); return }
        let wasInView = previous >= viewport.visibleStart && previous <= viewport.visibleEnd
        let jumped = abs(t - previous) > 0.5
        let started = session.isPlaying && !wasPlaying      // pressing Play shows the playhead
        wasPlaying = session.isPlaying
        if jumped || wasInView || started { viewport.reveal(t) }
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
    private func snapped(_ t: Double, excluding excluded: ItemID? = nil) -> Double {
        guard viewport.snapping else { return t }
        let reach = Double(6 / pixelsPerSecond)
        var best = t, bestDistance = reach
        func consider(_ c: Double) {
            let d = abs(c - t)
            if d < bestDistance { best = c; bestDistance = d }
        }
        data.cuts.forEach(consider)
        data.boundaries.forEach { consider($0.time) }
        for g in data.gaps { consider(g.start); consider(g.end) }
        for r in data.runs { consider(r.time.start); consider(r.time.end) }
        for row in data.rows { for c in row.clips where c.item.id != excluded { consider(c.time.start); consider(c.time.end) } }
        if excluded != nil { consider(session.playhead) }
        // Word edges, so a selection starts and ends between words rather than inside one.
        for w in data.words where abs(w.time.start - t) < reach || abs(w.time.end - t) < reach {
            consider(w.time.start); consider(w.time.end)
        }
        return best
    }

    /// The marker whose flag is under a point on the ruler.
    private func marker(at p: NSPoint) -> (marker: Marker, time: Double)? {
        session.placedMarkers.last { m in
            let mx = x(for: m.time)
            return p.x >= mx - 3 && p.x <= mx + 11
        }
    }

    /// The clip edge (spine segment start or end) within 5 pt of a point on the scene row.
    private func clipEdge(at p: NSPoint) -> (segment: ResolvedVideo.PlacedSegment, atStart: Bool)? {
        guard case .spine = hit(at: p) else { return nil }
        let reach: CGFloat = 5
        var best: (ResolvedVideo.PlacedSegment, Bool, CGFloat)?
        // Only pieces near the pointer (this runs on every mouse move).
        let lo = time(for: p.x - reach), hi = time(for: p.x + reach)
        for placed in session.resolved.segments where placed.timeline.end >= lo && placed.timeline.start <= hi {
            for (atStart, t) in [(true, placed.timeline.start), (false, placed.timeline.end)] {
                let d = abs(x(for: t) - p.x)
                if d <= reach, best == nil || d < best!.2 { best = (placed, atStart, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The start or end edge of a layer item within 5 pt of a point (only on items wide enough
    /// that the middle can still be clicked to select them).
    private func itemEdge(at p: NSPoint) -> (clip: TimelineData.Clip, atStart: Bool)? {
        guard p.x >= lanesX, p.y >= metrics.rulerHeight else { return nil }
        let rects = rowRects()
        guard let i = rects.firstIndex(where: { $0.minY <= p.y && p.y < $0.maxY }), data.rows[i].kind != .scene else { return nil }
        let reach: CGFloat = 5
        var best: (TimelineData.Clip, Bool, CGFloat)?
        for clip in data.rows[i].clips where clip.item.speechSync == nil {     // (locked to speech: no trimming)
            let x0 = x(for: clip.time.start), x1 = x(for: clip.time.end)
            guard x1 - x0 >= 14 else { continue }
            for (atStart, x) in [(true, x0), (false, x1)] {
                let d = abs(x - p.x)
                if d <= reach, best == nil || d < best!.2 { best = (clip, atStart, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// Where a dragged item edge lands: on the nearest word edge (the start of a word for the
    /// item's start, the end of a word for its end), never past the other edge. Items that
    /// aren't attached to words (e.g. music from 0:00) move freely, with the usual snapping.
    private func itemEdgeTarget(_ resize: ItemResize, pointer t: Double) -> (Anchor, Double) {
        let resolved = session.resolved
        // Videos and sounds on layers: the edge moves freely (with the usual snapping), but
        // stays attached to the speech there. The start can't go before the file's start,
        // nor the end past the file's end.
        if case .media(let id, _) = resize.item.content {
            let offset = resize.item.mediaOffset ?? 0
            let fileLength = session.project.source(id).map { $0.kind == .image ? Double.infinity : $0.duration } ?? .infinity
            var v = snapped(t)
            if resize.atStart {
                v = min(max(v, resize.original.start - offset, 0), resize.original.end - 0.1)
            } else {
                v = max(min(v, resize.original.start + fileLength - offset), resize.original.start + 0.1)
            }
            return (resolved.anchor(at: v), v)
        }
        // Captions of the scenes' words cover whole words: their edges jump from word to word.
        // Everything else (titles, voiceover captions…) moves freely, with the usual snapping
        // (word edges nearby, cuts, other items). Requiring a word edge left a title over
        // footage with few words (e.g. muted under a voiceover) unable to get shorter.
        let coversSceneWords: Bool = {
            if case .captions(let c) = resize.item.content { return c.layer == nil }
            return false
        }()
        guard coversSceneWords else {
            let v = snapped(t, excluding: resize.item.id)
            let clamped = max(0, resize.atStart ? min(v, resize.original.end - 0.1) : max(v, resize.original.start + 0.1))
            // An edge attached to speech stays attached (to the speech at its new place), so it
            // still follows cuts; one at a fixed time stays fixed.
            if case .absolute = (resize.atStart ? resize.item.start : resize.item.end) {
                return (.absolute(clamped), clamped)
            }
            return (resolved.anchor(at: clamped), clamped)
        }
        var best: (WordID, Double)?
        for id in resolved.keptWords {
            guard let w = resolved.wordTimes[id] else { continue }
            let edge = resize.atStart ? w.start : w.end
            // Keep at least one word inside the item.
            if resize.atStart ? edge >= resize.original.end - 0.001 : edge <= resize.original.start + 0.001 { continue }
            if best == nil || abs(edge - t) < abs(best!.1 - t) { best = (id, edge) }
        }
        guard let (id, edge) = best else {
            return (resize.atStart ? resize.item.start : resize.item.end, resize.atStart ? resize.original.start : resize.original.end)
        }
        return (.word(id, edge: resize.atStart ? .start : .end, offset: 0), edge)
    }

    #if DEBUG
    /// Test hook for -testDragItemEnd (see init): resizes an item's end as a mouse drag would.
    private func testDragEnd(label: String, by seconds: Double) {
        guard let clip = data.rows.lazy.flatMap(\.clips).first(where: { $0.item.label.hasPrefix(label) }) else { return }
        var resize = ItemResize(item: clip.item, atStart: false, original: clip.time, anchor: clip.item.end, time: clip.time)
        let (anchor, edge) = itemEdgeTarget(resize, pointer: clip.time.end - seconds)
        resize.anchor = anchor
        resize.time = TimeRange(clip.time.start, edge)
        session.selection = .item(clip.item.id)
        session.moveItemEdge(resize.item, atStart: false, to: resize.anchor, from: resize.original, newTime: resize.time)
    }
    #endif

    /// Where the round fade handles of a selected sound or music clip are: at its top corners,
    /// moved inwards by its fade lengths.
    func fadeHandles(_ clip: TimelineData.Clip, row: NSRect) -> (in: NSPoint, out: NSPoint) {
        let (fi, fo) = AudioEnvelope.fades(clip.item, length: clip.time.duration)
        let x0 = x(for: clip.time.start), x1 = x(for: clip.time.end)
        let y = row.minY + 8
        return (NSPoint(x: x0 + 5 + CGFloat(fi) * pixelsPerSecond, y: y),
                NSPoint(x: x1 - 5 - CGFloat(fo) * pixelsPerSecond, y: y))
    }

    /// The fade handle of the selected sound under the pointer, if any.
    private func fadeHandle(at p: NSPoint) -> (clip: TimelineData.Clip, atStart: Bool)? {
        guard case .item(let id) = session.selection, p.x >= lanesX else { return nil }
        let rects = rowRects()
        for (row, rect) in zip(data.rows, rects) {
            guard case .audio = row.kind, rect.minY <= p.y, p.y < rect.maxY,
                  let clip = row.clips.first(where: { $0.item.id == id }), clip.item.speechSync == nil,
                  x(for: clip.time.end) - x(for: clip.time.start) >= 30 else { continue }
            let (a, b) = fadeHandles(clip, row: rect)
            if hypot(p.x - a.x, p.y - a.y) <= 7 { return (clip, true) }
            if hypot(p.x - b.x, p.y - b.y) <= 7 { return (clip, false) }
        }
        return nil
    }

    /// Whether an item can be dragged along the timeline (everything but captions).
    static func isMovable(_ item: Item) -> Bool {
        if case .captions = item.content { return false }
        return item.speechSync == nil            // a screen share locked to speech follows the speech
    }

    /// Where a moved item starts: shifted by how far the pointer has gone, never before 0:00.
    /// With snapping on, its start, or else its end, lands on a nearby edge or the playhead.
    private func movedStart(_ move: ItemMove, pointer t: Double) -> Double {
        let length = move.original.duration
        let start = max(0, move.original.start + t - move.grab)
        if viewport.snapping {
            let s = snapped(start, excluding: move.item.id)
            if s != start { return max(0, s) }
            let e = snapped(start + length, excluding: move.item.id)
            if e != start + length { return max(0, e - length) }
        }
        return start
    }

    /// While dragging a media item's start: how far into its file it would start.
    private func mediaOffset(_ resize: ItemResize) -> Double? {
        guard resize.atStart, case .media(let id, _) = resize.item.content,
              session.project.source(id)?.kind != .image else { return resize.item.mediaOffset }
        return max(0, (resize.item.mediaOffset ?? 0) + resize.time.start - resize.original.start)
    }

    /// The timeline time under the pointer, kept inside the lanes.
    private func pointerTime(_ p: NSPoint) -> Double {
        time(for: min(max(p.x, lanesX), bounds.maxX))
    }

    private func scrub(to p: NSPoint) {
        session.seek(to: snapped(time(for: min(max(p.x, lanesX), bounds.maxX))))
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        takeFocus()
        let p = convert(event.locationInWindow, from: nil)
        dragMode = .none
        // The buttons between two scenes sit on top of everything.
        if let b = insertButton(at: p) {
            session.insertBlankScene(at: b.time)
            return
        }
        if let b = transitionButton(at: p) {
            showTransitionPopover(b)
            return
        }
        if let (clip, atStart) = fadeHandle(at: p) {
            let current = AudioEnvelope.fades(clip.item, length: clip.time.duration)
            dragMode = .fade(FadeDrag(item: clip.item, atStart: atStart, time: clip.time,
                                      seconds: atStart ? current.in : current.out))
            return
        }
        switch hit(at: p) {
        case .header:
            break
        case .clip(let id):
            // ⇧- or ⌘-click adds the item to the selection (or takes it out), to copy, move
            // or delete several items together (QUICK-001).
            if !event.modifierFlags.intersection([.shift, .command]).isEmpty {
                session.toggleSelected(id)
                return
            }
            if let (clip, atStart) = itemEdge(at: p) {
                // Grab an item's edge to make it cover more or fewer words.
                session.selection = .item(clip.item.id)
                dragMode = .resizeItem(ItemResize(item: clip.item, atStart: atStart, original: clip.time,
                                                  anchor: atStart ? clip.item.start : clip.item.end, time: clip.time))
            } else {
                // Clicking one of several selected items keeps them all selected, so they can
                // be dragged together.
                var wasSelected = false
                if case .item(id) = session.selection { wasSelected = true }
                if !session.isSelected(id) { session.selection = .item(id) }
                // Dragging the middle moves the whole item left or right (not captions,
                // which follow the whole script).
                let clips = data.rows.lazy.flatMap(\.clips)
                if let clip = clips.first(where: { $0.item.id == id }), Self.isMovable(clip.item) {
                    let others = clips.filter { $0.item.id != id && self.session.isSelected($0.item.id) && Self.isMovable($0.item) }
                    dragMode = .moveItem(ItemMove(item: clip.item, original: clip.time,
                                                  others: others.map { ($0.item, $0.time) },
                                                  grab: pointerTime(p), start: clip.time.start,
                                                  wasSelected: wasSelected))
                } else if wasSelected {
                    // Captions can't be dragged sideways: clicking them again deselects at once.
                    session.selection = .none
                }
            }
        case .spine:
            // ⇧- or ⌘-click picks the whole scene, to copy it or save it as a combo together
            // with items over it (e.g. an intro clip and its music).
            if !event.modifierFlags.intersection([.shift, .command]).isEmpty {
                session.toggleSceneSelected(at: pointerTime(p))
                return
            }
            if case .items = session.selection { session.selection = .none }
            if let (segment, atStart) = clipEdge(at: p), segment.segment.hold == nil {   // (a freeze frame has no edges to trim)
                // Grab a clip edge to trim it.
                let duration = session.project.source(segment.segment.source)?.duration ?? segment.segment.range.end
                dragMode = .trim(Trim(segment: segment, atStart: atStart, sourceDuration: duration,
                                      newRange: segment.segment.range))
            } else if event.clickCount == 2, let placed = session.resolved.segment(at: pointerTime(p)) {
                // Double-click selects the whole clip (Delete then removes it).
                session.selection = .range(placed.timeline)
            } else {
                // Click moves the playhead; on a pause it also selects the whole pause, so
                // Delete removes it in one go. Dragging selects a range.
                let raw = pointerTime(p)
                let t = snapped(raw)
                if let i = data.gaps.firstIndex(where: { $0.contains(raw) }), i < data.gapWords.count {
                    session.selection = .gap(afterWord: data.gapWords[i])
                    session.seek(to: data.gaps[i].start)
                } else {
                    if case .range = session.selection { session.selection = .none }
                    if case .gap = session.selection { session.selection = .none }
                    session.seek(to: t)
                }
                dragMode = .select(anchor: t, dragged: false)
            }
        case .ruler, .empty:
            // A marker's flag on the ruler: click goes there, double-click edits its note.
            if p.y < metrics.rulerHeight, let marker = marker(at: p) {
                if event.clickCount == 2 { session.editMarker(marker.marker.id) } else { session.seek(to: marker.time) }
                return
            }
            // The edge grab area reaches a few points outside the item.
            if let (clip, atStart) = itemEdge(at: p) {
                session.selection = .item(clip.item.id)
                dragMode = .resizeItem(ItemResize(item: clip.item, atStart: atStart, original: clip.time,
                                                  anchor: atStart ? clip.item.start : clip.item.end, time: clip.time))
                return
            }
            // A click on an empty part of the timeline (or the ruler) deselects layer items,
            // so their boxes leave the preview.
            session.deselectItems()
            dragMode = .scrub
            scrub(to: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if case .none = dragMode { return }
        // Dragging past either edge pans the view a little, so you can go beyond it.
        if p.x > bounds.maxX - 8 { viewport.visibleStart += viewport.visibleDuration * 0.02; viewport.clamp() }
        if p.x < lanesX + 8, viewport.visibleStart > 0 { viewport.visibleStart -= viewport.visibleDuration * 0.02; viewport.clamp() }

        switch dragMode {
        case .scrub:
            scrub(to: p)
        case .select(let anchor, let dragged):
            let t = snapped(pointerTime(p))
            guard dragged || abs(x(for: t) - x(for: anchor)) > 3 else { return }
            dragMode = .select(anchor: anchor, dragged: true)
            session.selection = .range(TimeRange(min(anchor, t), max(anchor, t)))
        case .trim(var trim):
            let t = snapped(time(for: p.x))
            let seg = trim.segment
            if trim.atStart {
                // Moving the start edge right trims material away; left brings earlier material back.
                // (At another speed, a timeline second is `rate` seconds of the recording.)
                let start = min(max(0, seg.sourceTime(forTimeline: t)), seg.segment.range.end - 0.05)
                trim.newRange = TimeRange(start, seg.segment.range.end)
                let edge = seg.timelineTime(forSource: start)
                trimPreview = (edge, TimeRange(min(edge, seg.timeline.start), max(edge, seg.timeline.start)),
                               start < seg.segment.range.start)
            } else {
                let end = max(min(trim.sourceDuration, seg.segment.range.end + (t - seg.timeline.end) * seg.segment.rate),
                              seg.segment.range.start + 0.05)
                trim.newRange = TimeRange(seg.segment.range.start, end)
                let edge = seg.timeline.end + (end - seg.segment.range.end) / seg.segment.rate
                trimPreview = (edge, TimeRange(min(edge, seg.timeline.end), max(edge, seg.timeline.end)),
                               end > seg.segment.range.end)
            }
            dragMode = .trim(trim)
            needsDisplay = true
        case .resizeItem(var resize):
            let (anchor, edge) = itemEdgeTarget(resize, pointer: time(for: p.x))
            resize.anchor = anchor
            resize.time = resize.atStart ? TimeRange(edge, resize.original.end) : TimeRange(resize.original.start, edge)
            dragMode = .resizeItem(resize)
            itemPreviews = [resize.item.id: (resize.time, mediaOffset(resize))]
            needsDisplay = true
        case .moveItem(var move):
            let t = pointerTime(p)
            guard move.dragged || abs(x(for: t) - x(for: move.grab)) > 3 else { return }
            move.dragged = true
            move.start = movedStart(move, pointer: t)
            // Several selected items move together; none goes before 0:00.
            let earliest = move.others.map(\.original.start).min() ?? move.original.start
            move.start = max(move.start, move.original.start - earliest)
            dragMode = .moveItem(move)
            let delta = move.start - move.original.start
            itemPreviews = [:]
            for (item, original) in [(move.item, move.original)] + move.others {
                itemPreviews[item.id] = (TimeRange(original.start + delta, original.end + delta), item.mediaOffset)
            }
            NSCursor.closedHand.set()
            needsDisplay = true
        case .fade(var drag):
            // From the corner: 5 pt in is "no fade", then one second per second of timeline.
            let edge = x(for: drag.atStart ? drag.time.start : drag.time.end)
            let points = drag.atStart ? p.x - edge - 5 : edge - 5 - p.x
            let limit = min(AudioEnvelope.maxFade, drag.time.duration / 2)
            drag.seconds = min(limit, max(0, (Double(points / pixelsPerSecond) * 10).rounded() / 10))
            dragMode = .fade(drag)
            var item = drag.item
            if drag.atStart { item.fadeIn = drag.seconds } else { item.fadeOut = drag.seconds }
            fadePreview = item
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case .trim(let trim) = dragMode, trim.newRange != trim.segment.segment.range {
            session.trimSegment(trim.segment.segment.id, to: trim.newRange)
        }
        if case .resizeItem(let resize) = dragMode, resize.time != resize.original {
            session.moveItemEdge(resize.item, atStart: resize.atStart, to: resize.anchor,
                                 from: resize.original, newTime: resize.time)
        }
        if case .moveItem(let move) = dragMode {
            if move.dragged, abs(move.start - move.original.start) > 0.0001 {
                if move.others.isEmpty {
                    session.moveItem(move.item, from: move.original, toStart: move.start)
                } else {
                    session.moveItems([(move.item, move.original)] + move.others, by: move.start - move.original.start)
                }
            } else if !move.dragged, !move.others.isEmpty {
                // A click (no drag) on one of several selected items selects just that one.
                session.selection = .item(move.item.id)
            } else if !move.dragged, move.wasSelected {
                // A click (no drag) on the item that was already selected deselects it.
                session.selection = .none
            }
        }
        // A click (no drag) on a scene, not on a pause: selects the whole scene, so Delete
        // removes it.
        if case .select(let anchor, false) = dragMode {
            if case .gap = session.selection {} else { session.selectScene(at: anchor) }
        }
        if case .fade(let drag) = dragMode {
            var item = drag.item
            let v: Double? = drag.seconds < 0.05 ? nil : drag.seconds
            if drag.atStart { item.fadeIn = v } else { item.fadeOut = v }
            if item != drag.item {
                session.updateItem(item, label: v == nil ? "Remove fade" : (drag.atStart ? "Fade in" : "Fade out"))
            }
        }
        trimPreview = nil
        fadePreview = nil
        itemPreviews = [:]
        dragMode = .none
        needsDisplay = true
    }

    // MARK: - Cursor: a resize cursor over clip edges

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let b = insertButton(at: p) {
            hoveredInsert = b.segment
            hoveredBoundary = nil
            toolTip = "Insert scene"
            NSCursor.pointingHand.set()
            return
        }
        hoveredInsert = nil
        if let b = transitionButton(at: p) {
            hoveredBoundary = b.segment
            toolTip = "Edit transition"
            NSCursor.pointingHand.set()
            return
        }
        hoveredBoundary = nil
        toolTip = nil
        if fadeHandle(at: p) != nil {
            NSCursor.resizeLeftRight.set()
            toolTip = "Drag to fade"
        } else if clipEdge(at: p) != nil || itemEdge(at: p) != nil {
            NSCursor.resizeLeftRight.set()
        } else if case .clip(let id) = hit(at: p),
                  data.rows.lazy.flatMap(\.clips).first(where: { $0.item.id == id }).map({ Self.isMovable($0.item) }) == true {
            NSCursor.openHand.set()      // the middle of an item: drag to move it
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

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
        // J K L S C T M Z ; (shared with the transcript: EditorSession+Shortcuts.swift).
        if plain, let key = event.charactersIgnoringModifiers, session.handleShortcutKey(key) { return }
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
