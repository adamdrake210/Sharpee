import AppKit
import SwiftUI
import EditorCore

/// Scene boundaries on the timeline (EDIT-007): the round transition button between two
/// scenes, the popover it opens to add a transition (OVL-003) or join the scenes again, and
/// the small "+" above it that inserts a blank scene there (EDIT-008). The very start of the
/// video has a "+" too, to put scenes in before the first one.
extension TimelineView {
    static let transitionButtonSize: CGFloat = 22
    static let insertButtonSize: CGFloat = 15

    /// A place a "+" inserts a scene: between two scenes, or the very start of the video.
    struct InsertPoint {
        let time: Double
        /// The scene piece that starts there (identifies the button for hovering).
        let segment: SegmentID
        var isStart: Bool { time == 0 }
    }

    /// Every "+": the start of the video, then each scene boundary.
    var insertPoints: [InsertPoint] {
        guard let first = session.resolved.segments.first else { return [] }
        return [InsertPoint(time: 0, segment: first.segment.id)]
            + data.boundaries.map { InsertPoint(time: $0.time, segment: $0.segment) }
    }

    /// The "+" for an insert point, in the label strip at the top of the scenes: centred on a
    /// cut, or just inside the start of the first scene (so it isn't half off the edge).
    func insertButtonRect(_ point: InsertPoint) -> NSRect? {
        guard let i = data.rows.firstIndex(where: { $0.kind == .scene }) else { return nil }
        let row = rowRects()[i]
        let size = Self.insertButtonSize
        let cy = row.minY + 3 + metrics.clipLabelHeight / 2
        let cx = point.isStart ? x(for: 0) + size / 2 + 3 : x(for: point.time)
        return NSRect(x: cx - size / 2, y: cy - size / 2, width: size, height: size)
    }

    /// The "+" under a point. (Runs on every mouse move, so only the buttons near the
    /// pointer are measured, not every scene boundary.)
    func insertButton(at p: NSPoint) -> InsertPoint? {
        guard p.x >= lanesX else { return nil }
        let near = Self.insertButtonSize + 8
        return insertPoints.first { point in
            let cx = point.isStart ? x(for: 0) + Self.insertButtonSize / 2 + 3 : x(for: point.time)
            guard abs(cx - p.x) <= near else { return false }
            return insertButtonRect(point).map { $0.insetBy(dx: -2, dy: -2).contains(p) } ?? false
        }
    }

    /// Draws every visible "+".
    func drawInsertButtons() {
        for point in insertPoints where isTimeVisible(point.time) {
            guard let plus = insertButtonRect(point), plus.minX >= lanesX - 1 else { continue }
            let hovered = hoveredInsert == point.segment
            let circle = NSBezierPath(ovalIn: plus)
            (hovered ? Theme.accent : Theme.controlBackground).setFill()
            circle.fill()
            Theme.clipBorder.setStroke()
            circle.lineWidth = 1
            circle.stroke()
            // A plus sign.
            (hovered ? Theme.onAccent : Theme.label).setFill()
            NSRect(x: plus.midX - 3.5, y: plus.midY - 0.75, width: 7, height: 1.5).fill()
            NSRect(x: plus.midX - 0.75, y: plus.midY - 3.5, width: 1.5, height: 7).fill()
        }
    }

    /// The button for a boundary: centred on the cut, halfway down the filmstrip.
    func transitionButtonRect(_ b: TimelineData.SceneBoundary) -> NSRect? {
        guard let i = data.rows.firstIndex(where: { $0.kind == .scene }) else { return nil }
        let row = rowRects()[i]
        let m = metrics
        let top = row.minY + 3, height = row.height - 6
        let filmHeight = height - m.clipLabelHeight - m.wordsHeight - m.waveformHeight
        let size = Self.transitionButtonSize
        let cx = x(for: b.time), cy = top + m.clipLabelHeight + filmHeight / 2
        return NSRect(x: cx - size / 2, y: cy - size / 2, width: size, height: size)
    }

    /// The boundary whose button is under a point.
    func transitionButton(at p: NSPoint) -> TimelineData.SceneBoundary? {
        guard p.x >= lanesX else { return nil }
        let near = Self.transitionButtonSize + 8
        return data.boundaries.first { b in
            guard abs(x(for: b.time) - p.x) <= near else { return false }   // (cheap check first)
            return transitionButtonRect(b).map { $0.insetBy(dx: -2, dy: -2).contains(p) } ?? false
        }
    }

    /// Draws every visible boundary's button (and every "+"). With a crossfade, the button is
    /// filled, shows the fade's length, and the fade's stretch is tinted on the filmstrip.
    func drawTransitionButtons(in row: NSRect) {
        let m = metrics
        let top = row.minY + 3, height = row.height - 6
        let filmHeight = height - m.clipLabelHeight - m.wordsHeight - m.waveformHeight
        drawInsertButtons()
        for b in data.boundaries where isTimeVisible(b.time) {
            guard let rect = transitionButtonRect(b) else { continue }
            let hasFade = b.transition != nil

            if let w = b.window {
                // The stretch the fade covers.
                Theme.accentFill.setFill()
                NSBezierPath(roundedRect: NSRect(x: x(for: w.start), y: top + m.clipLabelHeight,
                                                 width: x(for: w.end) - x(for: w.start), height: filmHeight),
                             xRadius: 3, yRadius: 3).fill()
            }

            let circle = NSBezierPath(ovalIn: rect)
            (hasFade ? Theme.accent : Theme.controlBackground).setFill()
            circle.fill()
            let hovered = hoveredBoundary == b.segment
            (hovered ? Theme.accentSelectionRing : Theme.clipBorder).setStroke()
            circle.lineWidth = hovered ? 2 : 1
            circle.stroke()

            if let symbol = hourglass(filled: hasFade) {
                let s = symbol.size
                symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            }

            if let t = b.transition {
                // The fade's length in a small badge, bottom-right of the button (as in Descript).
                let text = Self.seconds(b.window?.duration ?? t.duration)
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                                            .foregroundColor: NSColor.white]
                let size = (text as NSString).size(withAttributes: attrs)
                let badge = NSRect(x: rect.maxX - 4, y: rect.maxY - 6, width: size.width + 8, height: size.height + 2)
                NSColor(white: 0.15, alpha: 0.9).setFill()
                NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
                (text as NSString).draw(at: NSPoint(x: badge.minX + 4, y: badge.minY + 1), withAttributes: attrs)
            }
        }
    }

    /// The transition button's icon, made once per look (light or dark, filled or not) rather
    /// than for every button on every redraw.
    private static var hourglasses: [String: NSImage] = [:]
    private func hourglass(filled: Bool) -> NSImage? {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(filled) \(dark)"
        if let image = Self.hourglasses[key] { return image }
        var image: NSImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {      // (so the theme colours resolve for this look)
            let color = (filled ? Theme.onAccent : Theme.label).usingColorSpace(.sRGB) ?? .labelColor
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [color]))
            image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Edit transition")?.withSymbolConfiguration(config)
        }
        Self.hourglasses[key] = image
        return image
    }

    private func isTimeVisible(_ t: Double) -> Bool {
        t >= viewport.visibleStart - 1 && t <= viewport.visibleStart + viewport.visibleDuration + 1
    }

    /// "0.5s", "1.25s".
    static func seconds(_ d: Double) -> String {
        var s = String(format: "%.2f", d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + "s"
    }

    // MARK: Popover

    func showTransitionPopover(_ b: TimelineData.SceneBoundary) {
        guard let rect = transitionButtonRect(b) else { return }
        transitionPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient            // closes on a click elsewhere
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: TransitionPopover(
            session: session, segment: b.segment,
            onDone: { [weak self] in self?.transitionPopover?.close(); self?.transitionPopover = nil }))
        // Flipped view: .maxY is the bottom edge, so the popover opens below the button.
        popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
        transitionPopover = popover
    }
}

/// "Edit transition": None, Crossfade or Cross zoom, its length, and Join Scenes. Every change is one
/// undoable edit; the slider saves when released.
struct TransitionPopover: View {
    let session: EditorSession
    let segment: SegmentID
    let onDone: () -> Void

    /// The slider's value while dragging (nil = show the saved value).
    @State private var dragging: Double?

    private var index: Int? { session.video.spine.firstIndex { $0.id == segment } }
    private var fade: EditorCore.Transition? { index.flatMap { session.video.spine[$0].transition } }
    private var canJoin: Bool {
        guard let i = index, i > 0 else { return false }
        let spine = session.video.spine
        return spine[i].startsScene && spine[i].source == spine[i - 1].source
    }
    /// The fade as it will actually play, if shorter than asked for.
    private var shortenedTo: Double? {
        guard let i = index, let t = fade else { return nil }
        guard let placed = session.resolved.transitions.first(where: { $0.index == i }) else { return 0 }
        return placed.window.duration < t.duration - 0.01 ? placed.window.duration : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transition").font(.system(size: 13, weight: .semibold))
            Picker("", selection: Binding(get: { fade?.kind }, set: { kind in
                // Switching kind keeps the length.
                session.setTransition(segment, kind.map { EditorCore.Transition(kind: $0, duration: fade?.duration ?? 0.5) })
            })) {
                Text("None").tag(EditorCore.Transition.Kind?.none)
                ForEach(EditorCore.Transition.Kind.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            .pickerStyle(.segmented).labelsHidden()

            if let t = fade {
                let value = dragging ?? t.duration
                HStack {
                    Text("Length").font(.system(size: 11))
                    Spacer()
                    Text(TimelineView.seconds(value)).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
                Slider(value: Binding(get: { value }, set: { dragging = ($0 * 20).rounded() / 20 }),
                       in: EditorCore.Transition.durations) { editing in
                    if !editing, let d = dragging {
                        dragging = nil
                        if d != t.duration { session.setTransition(segment, EditorCore.Transition(kind: t.kind, duration: d)) }
                    }
                }
                .controlSize(.small)
                if let short = shortenedTo {
                    Text(short == 0
                         ? "No fade possible here: there's no picture beyond the cut on either side."
                         : "Plays as \(TimelineView.seconds(short)): there isn't more picture beyond the cut.")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()
            Button("Join Scenes") { onDone(); session.joinScenes(segment) }
                .disabled(!canJoin)
                .help(canJoin ? "Remove this split: the two scenes become one again."
                              : "Different recordings are always separate scenes.")
        }
        .padding(14)
        .frame(width: 280)
    }
}
