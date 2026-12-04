import SwiftUI
import EditorCore

/// The preview column (handoff §3.2): the 16:9 output frame, centred, with the transport
/// directly below it.
///
/// There's no media playback yet (that arrives with import, reusing the spike's compositor),
/// so the frame shows a placeholder picture. The overlays on top are real: they come from the
/// project's layers, appear when the playhead is inside their time range, and can be selected
/// and dragged.
struct PreviewColumn: View {
    let session: EditorSession

    var body: some View {
        GeometryReader { geo in
            let frame = frameSize(in: geo.size)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                PreviewCanvas(session: session)
                    .frame(width: frame.width, height: frame.height)
                TransportBar(session: session)
                    .frame(width: frame.width, height: Theme.transportHeight)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color(Theme.viewerBackground))
    }

    /// The largest frame of the video's shape (16:9, or 9:16 for a Short) that fits, leaving
    /// room for the transport and a margin.
    private func frameSize(in size: CGSize) -> CGSize {
        let canvas = session.video.canvas
        let aspect = Double(canvas.width) / Double(max(1, canvas.height))   // width ÷ height
        let maxW = max(160, size.width - 28)
        let maxH = max(90, size.height - Theme.transportHeight - 28)
        let w = min(maxW, maxH * aspect)
        return CGSize(width: w.rounded(), height: (w / aspect).rounded())
    }
}

/// The output frame plus editable overlays.
struct PreviewCanvas: View {
    let session: EditorSession
    /// While dragging the selected overlay: the new top-left, in normalised coordinates.
    @State private var dragPosition: CGPoint?
    /// The Shorts safe-zone guides are on (button below the preview).
    @AppStorage("ShortsSafeZones", store: .app) private var showSafeZones = false
    /// While dragging a vertical Short's picture sideways: how far, in points.
    @State private var cropShift: CGFloat?
    /// While resizing an image or video by a handle: its new place and size.
    @State private var resized: Transform?
    @State private var snappedToGuide = false
    /// While a captions box's side is dragged: its new centre and width (fractions of the frame).
    @State private var captionBox: (x: Double, width: Double)?
    /// A title's box while one of its sides is dragged: its left edge and width (0…1).
    @State private var titleBox: (x: Double, width: Double)?
    /// The title's width when the drag began (for a title that was as wide as its text).
    @State private var titleBoxStart: Double?
    @Environment(\.displayScale) private var displayScale

    /// Title-safe margin: 5% in from each edge.
    private let titleSafe = 0.05

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Group {
                    if let playback = session.playback {
                        PlayerView(player: playback.player)
                    } else {
                        PlaceholderPicture()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { session.selection = .none }
                // A vertical Short: drag the picture sideways to move the crop (SHORT-004).
                .gesture(cropDrag(canvas: size), including: isVertical ? .all : .subviews)
                .overlay {
                    if let shift = cropShift {
                        Label(shift < 0 ? "Show more of the right" : "Show more of the left",
                              systemImage: "arrow.left.and.right")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.black.opacity(0.6), in: Capsule())
                            .allowsHitTesting(false)
                    }
                }

                if let message = mediaMessage {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }

                ForEach(visibleItems(), id: \.item.id) { entry in
                    overlay(entry.item, kind: entry.kind, canvas: size)
                }

                if snappedToGuide || isSelectedOnGuide {
                    let centre = session.selectedItem.map { if case .captions = $0.item.content { true } else { false } } ?? false
                    SnapGuide(label: centre ? "Centre" : "Title-safe")
                        .frame(height: size.height)
                        .offset(x: size.width * (centre ? 0.5 : titleSafe))
                }

                if isVertical && showSafeZones { ShortsSafeZones(size: size) }

                if session.blurIsDraft {
                    DraftBlurChip()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(10)
                }
            }
            .clipped()
        }
    }

    private var isVertical: Bool { session.video.canvas.height > session.video.canvas.width }

    /// Dragging the picture of a vertical Short sideways moves the scene's crop: drag right to
    /// see more of the left of the recording. Saved for the scene when the drag ends (the
    /// picture then redraws).
    private func cropDrag(canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { cropShift = $0.translation.width }
            .onEnded { value in
                defer { cropShift = nil }
                guard let placed = session.scenePiece(at: session.playhead),
                      let source = session.project.source(placed.segment.source), source.pixelHeight > 0 else { return }
                // The recording's picture is as tall as the frame, so this many points wide.
                let pictureWidth = canvas.height * CGFloat(source.pixelWidth) / CGFloat(source.pixelHeight)
                let sourceTime = placed.segment.range.start + (session.playhead - placed.timeline.start)
                let now = placed.segment.cropX
                    ?? (session.video.followsFace ? session.faceTracks[source.id]?.x(at: sourceTime) : nil) ?? 0.5
                let x = now - Double(value.translation.width / pictureWidth)
                session.setSceneCrop(placed.segment.id, min(1, max(0, x)))
            }
    }

    /// Why there's no picture, if there's a reason.
    private var mediaMessage: String? {
        guard let playback = session.playback else { return nil }
        if let problem = playback.problem { return problem }
        if session.video.spine.isEmpty { return "Drop a recording here, or choose File ▸ Add Video…" }
        if !playback.missingFiles.isEmpty {
            return "Can't find " + playback.missingFiles.joined(separator: ", ") + ". It may be on a drive that isn't connected."
        }
        return nil
    }

    // MARK: Overlays

    private struct Entry { let item: Item; let kind: LayerKind }

    /// Visual items whose time range contains the playhead, back to front. The selected item is
    /// always shown, so it can be adjusted even when the playhead has moved off it.
    private func visibleItems() -> [Entry] {
        let t = session.playhead
        var entries: [Entry] = []
        for layer in session.video.layers where !layer.kind.isAudio {
            for item in layer.items {
                let isSelected = session.isSelected(item.id)
                if let r = session.resolved.itemTimes[item.id], r.contains(t) || isSelected {
                    entries.append(Entry(item: item, kind: layer.kind))
                }
            }
        }
        return entries
    }

    @ViewBuilder
    private func overlay(_ item: Item, kind: LayerKind, canvas: CGSize) -> some View {
        if case .captions(let c) = item.content {
            captionOverlay(item, captions: c, canvas: canvas)
        } else if case .title(let text, _) = item.content, let style = session.titleLook(item) {
            titleOverlay(item, text: text, style: style, kind: kind, canvas: canvas)
        } else {
            boxOverlay(item, kind: kind, canvas: canvas)
        }
    }

    /// A captions item: the cue at the playhead, drawn by the same renderer as the export (at
    /// the preview's own pixel size). Selected and between cues, it shows the next cue so it
    /// can still be seen and moved.
    @ViewBuilder
    private func captionOverlay(_ item: Item, captions: Captions, canvas: CGSize) -> some View {
        let selected = session.isSelected(item.id)
        let cues = session.captionCues(item)
        let t = session.playhead
        let cue = CaptionCues.cue(at: t, in: cues) ?? (selected ? (cues.first { $0.time.start >= t } ?? cues.last) : nil)
        let scale = max(1, displayScale)
        let pixels = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        let (transform, style) = captionLook(item, captions: captions, selected: selected)
        let highlight = style.mode == .wordByWord ? cue?.word(at: t) : nil
        if let cue, let r = CaptionRenderer.shared.render(cue.text, highlight: highlight, style: style,
                                                         scale: item.transform.scale, canvas: pixels) {
            let f = r.frame(transform: transform, canvas: pixels)
            let inset = r.margin / scale
            Image(decorative: r.image, scale: scale)
                .opacity(captions.onVideo ? 1 : 0.55)
                .overlay(alignment: .topLeading) {
                    if selected, let tag = anchorText(item) {
                        AnchorTag(text: captions.onVideo ? tag : tag + " · file only", color: Color(Theme.layer(.caption).stroke))
                            .fixedSize()
                            .offset(x: inset - 5, y: inset - 30)
                    }
                }
                .fixedSize()
                .offset(x: f.minX / scale, y: f.minY / scale)
                .onTapGesture { session.tapItem(item.id) }
                .gesture(dragGesture(item, canvas: canvas, centreSnap: true))
            if selected {
                // The box the lines wrap in: as wide as the style's width, centred where the
                // captions are, as tall as the caption. Its side handles change the width.
                let left = (transform.x - style.maxWidth / 2) * canvas.width
                let width = style.maxWidth * canvas.width
                let top = f.minY / scale + inset, height = max(10, (f.maxY - f.minY) / scale - 2 * inset)
                CaptionBoxFrame(width: width, height: height, help: "Drag to make the captions' box narrower or wider") { right, translation, ended in
                    resizeCaptionBox(item, captions: captions, fromRight: right, by: translation.width, ended: ended, canvas: canvas)
                }
                .offset(x: left, y: top)
            }
        }
    }

    /// Where a captions item is and how it looks right now: with a move, a style change or a
    /// box resize in progress applied.
    private func captionLook(_ item: Item, captions: Captions, selected: Bool) -> (Transform, CaptionStyle) {
        var transform = selected ? dragged(item.transform) : item.transform
        var style = session.captionStyleDraft?.item == item.id ? session.captionStyleDraft!.style : captions.style
        if selected, let box = captionBox { transform.x = box.x; style.maxWidth = box.width }
        return (transform, style)
    }

    /// Dragging a side of a captions box: the other side stays put, the width changes and the
    /// lines re-wrap as you drag. Saved as one undoable edit (width and place) when it ends.
    private func resizeCaptionBox(_ item: Item, captions: Captions, fromRight: Bool, by dx: CGFloat, ended: Bool, canvas: CGSize) {
        if ended {
            if let box = captionBox, abs(box.width - captions.style.maxWidth) > 0.001 || abs(box.x - item.transform.x) > 0.001 {
                session.updateCaptions(item.id, label: "Caption width") { c, changed in
                    c.style.maxWidth = box.width
                    changed.transform.x = box.x
                }
            }
            captionBox = nil
            return
        }
        session.selection = .item(item.id)
        let style = session.captionStyleDraft?.item == item.id ? session.captionStyleDraft!.style : captions.style
        let left = item.transform.x - style.maxWidth / 2, right = item.transform.x + style.maxWidth / 2
        let move = Double(dx / canvas.width)
        let minWidth = CaptionStyle.widths.lowerBound, maxWidth = CaptionStyle.widths.upperBound
        if fromRight {
            let r = min(max(right + move, left + minWidth), left + maxWidth)
            captionBox = ((left + r) / 2, r - left)
        } else {
            let l = max(min(left + move, right - minWidth), right - maxWidth)
            captionBox = ((l + right) / 2, right - l)
        }
    }

    /// A title, drawn by the same renderer as the export (at the preview's own pixel size).
    @ViewBuilder
    private func titleOverlay(_ item: Item, text: String, style: TitleStyle, kind: LayerKind, canvas: CGSize) -> some View {
        let selected = session.isSelected(item.id)
        let scale = max(1, displayScale)
        let pixels = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        let (transform, style) = titleShape(item, style: style, selected: selected)
        let a = titleAnimation(item)
        if let r = TitleRenderer.shared.render(text, style: style, scale: item.transform.scale, canvas: pixels, reveal: a.reveal) {
            let f = r.frame(transform: transform, canvas: pixels)
            let inset = r.margin / scale
            // The title's own width (inside the margin), in points and as a fraction of the frame.
            let width = (f.width - 2 * r.margin) / scale
            let shownWidth = Double(width / canvas.width)
            let unit = min(canvas.width, canvas.height) / 1080          // animations move in 1080p pixels
            Image(decorative: r.image, scale: scale)
                .blur(radius: a.blur * unit / 2)
                .scaleEffect(a.scale)
                .offset(x: a.shift * unit, y: -a.rise * unit)
                .opacity(a.opacity)
                .overlay(alignment: .topLeading) {
                    if selected {
                        // The title's box; its side handles make it narrower (the words wrap)
                        // or wider.
                        CaptionBoxFrame(width: width, height: max(10, (f.height - 2 * r.margin) / scale),
                                        help: "Drag to make the title's box narrower or wider") { right, translation, ended in
                            resizeTitleBox(item, width: shownWidth, fromRight: right, by: translation.width, ended: ended, canvas: canvas)
                        }
                        .offset(x: inset, y: inset)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if selected, let tag = anchorText(item) {
                        AnchorTag(text: tag, color: Color(Theme.layer(kind).stroke))
                            .fixedSize()
                            .offset(x: inset - 5, y: inset - 30)
                    }
                }
                .fixedSize()
                .offset(x: f.minX / scale, y: f.minY / scale)
                .onTapGesture { session.tapItem(item.id) }
                .gesture(dragGesture(item, canvas: canvas, centreSnap: false))
        }
    }

    /// Where a title is and how wide right now: with a move or a box resize in progress applied.
    private func titleShape(_ item: Item, style: TitleStyle, selected: Bool) -> (Transform, TitleStyle) {
        var transform = selected ? dragged(item.transform) : item.transform
        var style = style
        if selected, let box = titleBox { transform.x = box.x; style.boxWidth = box.width }
        return (transform, style)
    }

    /// Dragging a side of a title's box: the other side stays put, the width changes and the
    /// words re-wrap as you drag. `width`: the box's width as drawn (0…1). Saved as one
    /// undoable edit (width and place) when it ends.
    private func resizeTitleBox(_ item: Item, width: Double, fromRight: Bool, by dx: CGFloat, ended: Bool, canvas: CGSize) {
        if ended {
            if let box = titleBox, box.width != item.titleWidth || abs(box.x - item.transform.x) > 0.001 {
                var changed = item
                changed.titleWidth = box.width
                changed.transform.x = box.x
                session.updateItem(changed, label: "Title width")
            }
            titleBox = nil
            titleBoxStart = nil
            return
        }
        session.selection = .item(item.id)
        // Measured from the width when the drag started (the translation is from there too).
        if titleBoxStart == nil { titleBoxStart = item.titleWidth ?? width }
        let start = titleBoxStart ?? width
        let left = item.transform.x, right = left + start
        let move = Double(dx / canvas.width)
        let minWidth = TitleStyle.widths.lowerBound, maxWidth = TitleStyle.widths.upperBound
        // The sides stop at the frame's edges.
        if fromRight {
            let r = min(max(right + move, left + minWidth), left + maxWidth, max(1, right))
            titleBox = (left, r - left)
        } else {
            let l = max(min(left + move, right - minWidth), right - maxWidth, min(0, left))
            titleBox = (l, right - l)
        }
    }

    /// A title's in/out animation at the playhead (none when the playhead is outside it, e.g.
    /// a selected title shown while the playhead is elsewhere).
    private func titleAnimation(_ item: Item) -> TextAnimation.State {
        guard let r = session.resolved.itemTimes[item.id], r.contains(session.playhead) else { return .still }
        var a = TextAnimation.state(at: session.playhead - r.start, length: r.duration,
                                    in: item.animateIn, out: item.animateOut)
        // Keep a selected title visible enough to grab.
        if session.isSelected(item.id) { a.opacity = max(a.opacity, 0.35); a.reveal = max(a.reveal, 0.35) }
        return a
    }

    /// Height ÷ width of a media item's picture (16:9 if unknown).
    private func mediaAspect(_ item: Item) -> Double {
        guard case .media(let id, _) = item.content, let s = session.project.source(id),
              s.pixelWidth > 0, s.pixelHeight > 0 else { return 9.0 / 16 }
        return Double(s.pixelHeight) / Double(s.pixelWidth)
    }

    /// The transform with the drag in progress applied.
    private func dragged(_ t: Transform) -> Transform {
        guard let p = dragPosition else { return t }
        return Transform(x: p.x, y: p.y, scale: t.scale)
    }

    @ViewBuilder
    private func boxOverlay(_ item: Item, kind: LayerKind, canvas: CGSize) -> some View {
        let selected = session.isSelected(item.id)
        // While being moved or resized, it's drawn here at its new place (the video renderer
        // only redraws the picture once the change is saved).
        let shown = selected ? withResize(item) : item
        let origin = selected ? (dragPosition ?? CGPoint(x: shown.transform.x, y: shown.transform.y))
                              : CGPoint(x: item.transform.x, y: item.transform.y)
        let changing = selected && (dragPosition != nil || resized != nil)
        OverlayContent(item: shown, kind: kind, canvasWidth: canvas.width, aspect: mediaAspect(item),
                       ghost: changing ? stillImage(item) : nil)
            .overlay {
                if selected {
                    OverlaySelectionBox(handles: true)
                    ResizeHandles { handle, translation, ended in
                        resize(item, handle: handle, by: translation, ended: ended, canvas: canvas)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if selected, let tag = anchorText(item) {
                    AnchorTag(text: tag, color: Color(Theme.layer(kind).stroke))
                        .fixedSize()
                        .offset(x: -5, y: -30)
                }
            }
            .fixedSize()
            .offset(x: origin.x * canvas.width, y: origin.y * canvas.height)
            .onTapGesture { session.tapItem(item.id) }
            .gesture(dragGesture(item, canvas: canvas, centreSnap: false))
    }

    /// Dragging handle `handle` (0–7: top-left, top, top-right, left, right, bottom-left,
    /// bottom, bottom-right) by `translation` points. The image keeps its shape: corners and
    /// sides all make it bigger or smaller, with the opposite corner (or side) staying put.
    /// Saved as one undoable edit when the drag ends.
    private func resize(_ item: Item, handle: Int, by translation: CGSize, ended: Bool, canvas: CGSize) {
        if ended {
            if let t = resized, t != item.transform {
                var changed = item
                changed.transform = t
                session.updateItem(changed, label: "Resize \(item.label)")
            }
            resized = nil
            return
        }
        session.selection = .item(item.id)
        let aspect = mediaAspect(item) * canvas.width / canvas.height    // height ÷ width, in frame fractions
        resized = item.transform.resized(handle: handle, dx: translation.width / canvas.width,
                                         dy: translation.height / canvas.height, aspect: aspect)
    }

    /// The item with the resize in progress applied.
    private func withResize(_ item: Item) -> Item {
        var shown = item
        if let resized { shown.transform = resized }
        return shown
    }

    /// The picture of a still image on a layer, to draw while it's being moved or resized.
    private func stillImage(_ item: Item) -> NSImage? {
        guard case .media(let id, _) = item.content, let source = session.project.source(id), source.kind == .image,
              let package = session.packageURL, let url = MediaFiles.url(for: source, package: package) else { return nil }
        if let cached = Self.stills[url] { return cached }
        let image = NSImage(contentsOf: url)
        Self.stills[url] = image
        return image
    }
    @MainActor private static var stills: [URL: NSImage] = [:]

    /// Drag the selected overlay. It snaps to the title-safe line, and the new position is
    /// saved as one undoable edit when the drag ends.
    /// `centreSnap`: captions (positioned by their centre) snap to the middle of the frame
    /// instead of the title-safe line.
    private func dragGesture(_ item: Item, canvas: CGSize, centreSnap: Bool) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                session.selection = .item(item.id)
                var x = item.transform.x + value.translation.width / canvas.width
                let y = item.transform.y + value.translation.height / canvas.height
                let guide = centreSnap ? 0.5 : titleSafe
                snappedToGuide = abs(x - guide) < 0.012
                if snappedToGuide { x = guide }
                dragPosition = CGPoint(x: min(max(x, -0.5), 1), y: min(max(y, -0.5), 1))
            }
            .onEnded { _ in
                if let p = dragPosition {
                    var moved = item
                    moved.transform.x = p.x
                    moved.transform.y = p.y
                    session.updateItem(moved, label: "Move \(item.label)")
                }
                dragPosition = nil
                snappedToGuide = false
            }
    }


    private var isSelectedOnGuide: Bool {
        // Captions show the centre guide only while dragging.
        guard let item = session.selectedItem?.item else { return false }
        if case .captions = item.content { return false }
        return abs(item.transform.x - titleSafe) < 0.001
    }

    /// `on "ř." · 02:13.4` — which word the item is attached to.
    private func anchorText(_ item: Item) -> String? {
        guard case .word(let id, _, _) = item.start, let word = session.project.word(id)?.word else { return nil }
        let t = session.resolved.resolve(item.start)
        return "on “\(word.text)” · \(Timecode.string(t, decimals: 1))"
    }
}

/// Draws one overlay item at its natural size for the given canvas height.
struct OverlayContent: View {
    let item: Item
    let kind: LayerKind
    /// The frame's width in points (item sizes are fractions of it).
    let canvasWidth: CGFloat
    /// Height ÷ width of a media item's picture.
    var aspect: Double = 9.0 / 16
    /// The picture, drawn while the item is being moved or resized (the renderer redraws it
    /// only afterwards).
    var ghost: NSImage?

    var body: some View {
        let width = canvasWidth * item.transform.scale
        switch item.content {
        case .title, .captions:
            EmptyView()             // drawn by PreviewCanvas (titleOverlay, captionOverlay)
        case .image(let name):
            RoundedRectangle(cornerRadius: width / 60)
                .fill(Color.white.opacity(0.9))
                .overlay(Label(name, systemImage: "photo").font(.system(size: width / 20)).foregroundStyle(.secondary))
                .frame(width: width, height: width * 9 / 16)
        case .media:
            // The picture itself is drawn by the compositor (as in the export); this is just
            // the area to click and drag. Width = scale × the frame's width.
            ZStack {
                Rectangle().fill(Color.white.opacity(0.001))
                if let ghost { Image(nsImage: ghost).resizable().opacity(0.9) }
            }
            .frame(width: width, height: width * aspect)
        case .sound:
            EmptyView()
        }
    }
}

/// 1.5 pt accent outline offset 5 pt, with eight 7×7 white handles where the item can be
/// resized by dragging them (`ResizeHandles`).
struct OverlaySelectionBox: View {
    var handles = false

    var body: some View {
        GeometryReader { geo in
            let r = CGRect(origin: .zero, size: geo.size).insetBy(dx: -5, dy: -5)
            ZStack(alignment: .topLeading) {
                Rectangle().stroke(Color(Theme.accent), lineWidth: 1.5)
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                ForEach(handles ? 0..<8 : 0..<0, id: \.self) { i in
                    let p = Self.handlePoint(i, in: r)
                    Rectangle().fill(.white)
                        .overlay(Rectangle().stroke(Color(Theme.accent), lineWidth: 1))
                        .frame(width: 7, height: 7)
                        .offset(x: p.x - 3.5, y: p.y - 3.5)
                }
            }
        }
        .allowsHitTesting(false)
    }

    static func handlePoint(_ i: Int, in r: CGRect) -> CGPoint {
        let xs = [r.minX, r.midX, r.maxX], ys = [r.minY, r.midY, r.maxY]
        let positions = [(0, 0), (1, 0), (2, 0), (0, 1), (2, 1), (0, 2), (1, 2), (2, 2)]
        return CGPoint(x: xs[positions[i].0], y: ys[positions[i].1])
    }
}

/// Invisible grab areas over the selection box's eight handles (16 pt, bigger than the 7 pt
/// squares, so they're easy to hit), with a resize cursor. Reports the drag in points
/// (measured on the screen, so it stays steady while the box changes size).
struct ResizeHandles: View {
    let onDrag: (_ handle: Int, _ translation: CGSize, _ ended: Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let r = CGRect(origin: .zero, size: geo.size).insetBy(dx: -5, dy: -5)
            ZStack(alignment: .topLeading) {
                ForEach(0..<8, id: \.self) { i in
                    let p = OverlaySelectionBox.handlePoint(i, in: r)
                    Color.white.opacity(0.001)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { Self.cursor(i).push() } else { NSCursor.pop() }
                        }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { onDrag(i, $0.translation, false) }
                            .onEnded { onDrag(i, $0.translation, true) })
                        .offset(x: p.x - 8, y: p.y - 8)
                }
            }
        }
    }

    /// ↔ for the side handles, ↕ for top and bottom, a diagonal for the corners.
    private static func cursor(_ i: Int) -> NSCursor {
        switch i {
        case 3, 4: .resizeLeftRight
        case 1, 6: .resizeUpDown
        case 0, 7: .frameResize(position: .topLeft, directions: .all)
        default: .frameResize(position: .topRight, directions: .all)
        }
    }
}

/// The box a selected caption wraps in: a dashed outline with a handle in the middle of each
/// side, to make it narrower or wider (e.g. a narrow box on the left of the frame).
struct CaptionBoxFrame: View {
    let width: CGFloat
    let height: CGFloat
    let help: String
    /// (the right side?, drag in points, finished?)
    let onDrag: (_ right: Bool, _ translation: CGSize, _ ended: Bool) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(Color(Theme.accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(width: width, height: height)
                .allowsHitTesting(false)
            ForEach([false, true], id: \.self) { right in
                ZStack {
                    Color.white.opacity(0.001).frame(width: 16, height: 24)        // easy to grab
                    RoundedRectangle(cornerRadius: 2).fill(.white)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(Theme.accent), lineWidth: 1))
                        .frame(width: 6, height: 16)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { onDrag(right, $0.translation, false) }
                    .onEnded { onDrag(right, $0.translation, true) })
                .help(help)
                .offset(x: (right ? width : 0) - 8, y: height / 2 - 12)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// Small tag above the selected overlay: link icon plus the word it's attached to.
struct AnchorTag: View {
    let text: String
    let color: Color
    var body: some View {
        Label(text, systemImage: "link")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(color))
    }
}

/// 1 pt dashed vertical line with a small filled label at its top.
struct SnapGuide: View {
    let label: String
    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 0, y: 4000)) }
                .stroke(Color(Theme.snapGuide), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(width: 1)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(Theme.snapGuide)))
                .fixedSize()
                .offset(y: 8)
        }
        .allowsHitTesting(false)
    }
}

/// "Blur · draft quality": shown while blur preparation hasn't finished (spike finding).
struct DraftBlurChip: View {
    var body: some View {
        Label("Blur · draft quality", systemImage: "circle.lefthalf.filled")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.58)))
            .help("The sharp outline of the person is still being prepared (see Jobs). Until then it's found live while playing, so its edges can be a little rough. Export waits until it's ready.")
    }
}

/// Stand-in for the video frame until media playback is wired up.
struct PlaceholderPicture: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.32), Color(white: 0.18)], startPoint: .top, endPoint: .bottom)
            Image(systemName: "person.fill")
                .resizable().scaledToFit()
                .foregroundStyle(Color(white: 0.45))
                .padding(.top, 40)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// Timecode on the left, J / play / L in the middle, the video's shape (and Short guides) on the right.
struct TransportBar: View {
    let session: EditorSession

    /// Output size and frame rate, e.g. "1080p · 30 fps" (the rate follows the first recording).
    private var formatLabel: String {
        let canvas = session.video.canvas
        let fps = session.video.spine.first.flatMap { session.project.source($0.source)?.fps } ?? 30
        let rate = abs(fps - fps.rounded()) < 0.05 ? "\(Int(fps.rounded()))" : String(format: "%.2f", fps)
        return "\(min(canvas.width, canvas.height))p · \(rate) fps"
    }

    var body: some View {
        // Three parts side by side (not stacked), so on a narrow Short preview they squeeze
        // instead of overlapping; the outer two take equal room, keeping play in the middle.
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(Timecode.string(session.playhead))
                    .foregroundStyle(Color(Theme.label))
                Text("/ \(Timecode.string(session.duration))")
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .lineLimit(1)
            }
            .font(.system(size: 12, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 18) {
                Button { session.skip(-5) } label: { Image(systemName: "backward.fill") }
                    .help("Back 5 s (J)").accessibilityLabel("Back")
                Button { session.togglePlay() } label: {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15))
                }
                .help("Play or pause (Space)").accessibilityLabel(session.isPlaying ? "Pause" : "Play")
                Button { session.skip(5) } label: { Image(systemName: "forward.fill") }
                    .help("Forward 5 s (L)").accessibilityLabel("Forward")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(Theme.label))
            .fixedSize()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ShapeMenu(session: session, detail: formatLabel)
                if session.video.canvas.height > session.video.canvas.width {
                    SafeZonesToggle()
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 2)
    }
}


/// The video's shape, under the preview: "16:9" (landscape, for YouTube) or "9:16 Short"
/// (vertical, e.g. for phone footage filmed upright). Click to switch; the footage fills the
/// new frame (a landscape recording in a Short is cropped to its middle, or follows the face).
struct ShapeMenu: View {
    let session: EditorSession
    /// Size and frame rate, e.g. "1080p · 30 fps".
    let detail: String

    var body: some View {
        let vertical = session.video.canvas.isVertical
        Menu {
            // Toggles show a tick next to the current shape.
            Toggle("Landscape 16:9 (YouTube video)", isOn: Binding(get: { !vertical }, set: { if $0 { session.setVertical(false) } }))
            Toggle("Vertical 9:16 (Short)", isOn: Binding(get: { vertical }, set: { if $0 { session.setVertical(true) } }))
        } label: {
            // With the size and frame rate if there's room, else just the shape.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Image(systemName: vertical ? "rectangle.portrait" : "rectangle")
                    Text(vertical ? "9:16 Short" : "16:9").fontWeight(.medium)
                    Text("· \(detail)").foregroundStyle(Color(Theme.secondaryLabel))
                }
                HStack(spacing: 4) {
                    Image(systemName: vertical ? "rectangle.portrait" : "rectangle")
                    Text(vertical ? "9:16 Short" : "16:9").fontWeight(.medium)
                }
                HStack(spacing: 3) {
                    Image(systemName: vertical ? "rectangle.portrait" : "rectangle")
                    Text(vertical ? "9:16" : "16:9").fontWeight(.medium)
                }
                .fixedSize()
            }
            .font(.system(size: 12))
        }
        .menuStyle(.button).buttonStyle(.bordered).controlSize(.small)
        .help("The video's shape: landscape 16:9 or a vertical 9:16 Short. Click to change it.")
    }
}

/// Where YouTube's own buttons and text sit over a Short on a phone (roughly): the top bar, the
/// title, description and sound at the bottom, and the like / comment / share buttons down the
/// right. Shaded, so titles and captions can be kept clear of them. Not in the export.
struct ShortsSafeZones: View {
    let size: CGSize

    /// Fractions of the frame (from YouTube's Shorts layout on phones).
    static let top = 0.07, bottom = 0.22, right = 0.13, rightFrom = 0.38

    var body: some View {
        let w = size.width, h = size.height
        ZStack(alignment: .topLeading) {
            zone(CGRect(x: 0, y: 0, width: w, height: h * Self.top), "YouTube top bar")
            zone(CGRect(x: 0, y: h * (1 - Self.bottom), width: w, height: h * Self.bottom), "Title, description, sound")
            zone(CGRect(x: w * (1 - Self.right), y: h * Self.rightFrom, width: w * Self.right,
                        height: h * (1 - Self.bottom - Self.rightFrom)), "Buttons")
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func zone(_ r: CGRect, _ label: String) -> some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.28))
            Rectangle().stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                .lineLimit(2).multilineTextAlignment(.center).padding(2)
        }
        .frame(width: r.width, height: r.height)
        .offset(x: r.minX, y: r.minY)
    }
}

/// The button below a Short's preview that shows or hides the safe-zone guides (off unless
/// switched on: they're only a guide, and they cover the picture).
struct SafeZonesToggle: View {
    @AppStorage("ShortsSafeZones", store: .app) private var on = false
    var body: some View {
        Button { on.toggle() } label: {
            Label("Guides", systemImage: on ? "rectangle.dashed" : "rectangle").labelStyle(.titleAndIcon)
                .font(.system(size: 12))
        }
            .buttonStyle(.plain)
            .foregroundStyle(on ? Color(Theme.accent) : Color(Theme.secondaryLabel))
            .help(on ? "Hide where YouTube's buttons and text cover a Short" : "Show where YouTube's buttons and text cover a Short")
    }
}
