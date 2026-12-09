import SwiftUI
import EditorCore

/// The titles, captions, images and videos on the preview at the playhead, which can be
/// selected, dragged and resized. A view of its own because it changes on every frame while
/// the video plays: only this part of the preview is redrawn then, not the player and the
/// rest of the canvas (PreviewColumn.swift).
struct ItemOverlays: View {
    let session: EditorSession
    /// The canvas's size on screen.
    let size: CGSize
    /// While dragging the selected overlay: the new top-left, in normalised coordinates.
    @State private var dragPosition: CGPoint?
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
        ZStack(alignment: .topLeading) {
            ForEach(visibleItems(), id: \.item.id) { entry in
                overlay(entry.item, kind: entry.kind, canvas: size)
            }

            if snappedToGuide || isSelectedOnGuide {
                let centre = session.selectedItem.map { if case .captions = $0.item.content { true } else { false } } ?? false
                SnapGuide(label: centre ? "Centre" : "Title-safe")
                    .frame(height: size.height)
                    .offset(x: size.width * (centre ? 0.5 : titleSafe))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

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
        } else if item.hidesPicture != true {         // a hidden camera ("Screen only") has nothing to grab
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
            let changing = selected && (dragPosition != nil || captionBox != nil || session.captionStyleDraft?.item == item.id)
            Image(decorative: r.image, scale: scale)
                .opacity((captions.onVideo ? 1 : 0.55) * textOpacity(item, changing: changing))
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
            .contextMenu { stackMenu(item) }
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
            let changing = selected && (dragPosition != nil || titleBox != nil || session.titleStyleDraft?.item == item.id)
            Image(decorative: r.image, scale: scale)
                .blur(radius: a.blur * unit / 2)
                .scaleEffect(a.scale)
                .offset(x: a.shift * unit, y: -a.rise * unit)
                .opacity(a.opacity * textOpacity(item, changing: changing))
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
            .contextMenu { stackMenu(item) }
                .gesture(dragGesture(item, canvas: canvas, centreSnap: false))
        }
    }

    /// Right-click on a title, captions, image or video: move its layer forward or back
    /// (QUICK-010), as in Descript. Selects it too, like a click.
    @ViewBuilder
    private func stackMenu(_ item: Item) -> some View {
        if let layer = session.video.item(item.id)?.layer {
            let moves: [(String, EditOperation.StackMove, KeyEquivalent, EventModifiers)] = [
                ("Move Forward", .forward, "]", .command), ("Move Back", .backward, "[", .command),
                ("Bring to Front", .toFront, "]", [.command, .shift]), ("Send to Back", .toBack, "[", [.command, .shift]),
            ]
            ForEach(moves, id: \.0) { title, move, key, modifiers in
                Button(title) {
                    session.selection = .item(item.id)
                    session.moveLayer(layer.id, move)
                }
                .keyboardShortcut(key, modifiers: modifiers)
                .disabled(!session.canMoveLayer(layer.id, move))
            }
        }
    }

    /// How strongly to draw a title's or captions' view. Text with an image or video in front
    /// of it is drawn by the player, in its place among the layers (QUICK-010), so its view
    /// stays invisible: it still takes clicks and drags (SwiftUI skips fully transparent views,
    /// hence not quite 0). While it's being moved or restyled the view shows the change, over
    /// the picture, until it's saved (as a moved image's ghost does).
    private func textOpacity(_ item: Item, changing: Bool) -> Double {
        guard session.textUnderPictures.contains(item.id) else { return 1 }
        return changing ? 1 : 0.001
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

    /// Height ÷ width of a media item's picture as shown (its shape's box, e.g. 1 for a round
    /// bubble; 16:9 if unknown).
    private func mediaAspect(_ item: Item) -> Double {
        guard case .media(let id, _) = item.content, let s = session.project.source(id),
              s.pixelWidth > 0, s.pixelHeight > 0 else { return item.shownAspect(picture: 9.0 / 16) }
        return item.shownAspect(picture: Double(s.pixelHeight) / Double(s.pixelWidth))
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
            .contextMenu { stackMenu(item) }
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
