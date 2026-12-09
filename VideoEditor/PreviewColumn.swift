import SwiftUI
import EditorCore

/// The preview column (handoff §3.2): the 16:9 output frame, centred, with the transport
/// directly below it.
///
/// The frame shows the video (or a placeholder picture in the sample project). The overlays
/// on top come from the project's layers, appear when the playhead is inside their time
/// range, and can be selected, dragged and resized.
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
    /// The Shorts safe-zone guides are on (button below the preview).
    @AppStorage("ShortsSafeZones", store: .app) private var showSafeZones = false
    /// While dragging a vertical Short's picture sideways: how far, in points.
    @State private var cropShift: CGFloat?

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
                    let missing = !(session.playback?.missingFiles.isEmpty ?? true) && session.playback?.problem == nil
                    VStack(spacing: 8) {
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                        if missing {
                            // Point Sharpee at the file (or a copy of it) where it is now.
                            Button("Locate…") { session.locateMissingFiles() }
                                .controlSize(.small)
                                .help("Choose where the missing file is now. If it's on a camera or memory card, it's copied into the project.")
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(missing)
                }

                // Titles, captions and media at the playhead (their own view: they change as
                // the video plays, the rest of the canvas doesn't).
                ItemOverlays(session: session, size: size)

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
            return "Can't find " + playback.missingFiles.joined(separator: ", ") + ". It may be on a camera or drive that isn't connected: connect it, or locate the file."
        }
        return nil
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
            let height = width * aspect
            ZStack {
                Rectangle().fill(Color.white.opacity(0.001))
                if let ghost { Image(nsImage: ghost).resizable().scaledToFill().opacity(0.9) }
            }
            .frame(width: width, height: height)
            // In its shape (a round or rounded camera bubble), like the compositor draws it.
            .clipShape(RoundedRectangle(cornerRadius: (item.shape?.corners ?? 0) * min(width, height)))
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
