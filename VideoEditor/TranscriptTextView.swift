import AppKit
import Observation
import SwiftUI
import EditorCore

/// The transcript body (handoff §3.3): a custom AppKit view inside a scroll view.
///
/// - Layout is rebuilt only when the project or the shown video changes (`contentKey`), the
///   width changes, or the selected layer item changes (its chip is an inline element).
/// - Moving the playhead only invalidates the old and new current-word rectangles, so 30 fps
///   playback costs almost nothing even on a 3,000-word script.
/// - Interaction (mouse, keyboard, inline editing, the cut popover) lives in
///   `TranscriptTextView+Interaction.swift`.
final class TranscriptTextView: NSView {
    let session: EditorSession

    private(set) var layout = TranscriptLayout()
    private let measurer = TranscriptMeasurer()

    // What the current layout was built from; when any differs, we re-layout.
    private var layoutKey: EditorSession.ContentKey?
    private var layoutWidth: CGFloat = -1
    private var layoutAnchorKey: AnchorKey?
    private var layoutSelection: Selection = .none

    // Cheap per-frame state, compared against the session on every change notification.
    private(set) var currentWord: WordID?
    private var lastSelection: Selection = .none
    private var lastFocusedPane: FocusedPane?

    // Interaction state (used by the extension in TranscriptTextView+Interaction.swift).
    var dragAnchorWord: WordID?
    var didDrag = false
    var isTrackingWordClick = false
    var editingWord: WordID?
    var editField: NSTextField?
    var cutPopover: NSPopover?
    var hoveredCutBox: Int?
    var hoverWork: DispatchWorkItem?
    var trackingArea: NSTrackingArea?
    /// The selection popup (QUICK-009) and the selection it was shown for.
    var selectionPopup: NSHostingView<SelectionPopup>?
    var popupSelection: Selection?

    /// Identifies the anchor display so we know when to re-layout (chip position).
    private struct AnchorKey: Equatable {
        var kind: LayerKind
        var words: Set<WordID>
    }

    init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Transcript")
        observeSession()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // A flipped view has y = 0 at the top, like text: line 1 is above line 2.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Following the session

    /// `withObservationTracking` calls `onChange` once, the next time any property read inside
    /// the first closure changes. We then sync and register again. This keeps the AppKit view
    /// in step with the @Observable session without going through SwiftUI updates.
    private func observeSession() {
        withObservationTracking {
            _ = session.contentKey
            _ = session.playhead
            _ = session.selection
            _ = session.transcribing
            _ = session.focusedPane
            _ = session.isPlaying
        } onChange: { [weak self] in
            // onChange fires *before* the value is stored ("willSet"), so read it on the next
            // main-queue turn.
            Task { @MainActor [weak self] in
                self?.syncWithSession()
                self?.observeSession()
            }
        }
    }

    /// Brings the view up to date with the session, doing as little work as possible.
    func syncWithSession() {
        relayoutIfNeeded()

        // Current word: redraw just the old and new word boxes.
        let newCurrent = session.currentWord
        if newCurrent != currentWord {
            invalidateWord(currentWord)
            currentWord = newCurrent
            invalidateWord(newCurrent)
            if session.isPlaying { scrollWordIntoView(newCurrent) }
        }

        if session.selection != lastSelection {
            lastSelection = session.selection
            needsDisplay = true      // selections can span many lines; a full redraw is cheap
            hideSelectionPopupIfStale()
        }

        // ⌃` moved focus to the transcript: take keyboard focus. Only on the transition, so
        // we never steal focus from, say, an inspector text field.
        if session.focusedPane != lastFocusedPane {
            if session.focusedPane == .transcript, lastFocusedPane != nil, editingWord == nil,
               window?.firstResponder !== self {
                window?.makeFirstResponder(self)
            }
            lastFocusedPane = session.focusedPane
        }
    }

    // MARK: Layout

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width != layoutWidth { relayoutIfNeeded() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        relayoutIfNeeded(force: true)
    }

    func relayoutIfNeeded(force: Bool = false) {
        let width = bounds.width
        let content = session.contentKey
        let selection = session.selection
        // Fast path for playhead ticks: nothing that affects layout has changed.
        guard force || width != layoutWidth || content != layoutKey || selection != layoutSelection else { return }
        guard width > 0 else { return }
        layoutSelection = selection
        let anchored = session.selectedItemAnchoredWords
        let key = anchored.map { AnchorKey(kind: $0.kind, words: $0.words) }
        guard force || width != layoutWidth || content != layoutKey || key != layoutAnchorKey else { return }

        layoutWidth = width
        layoutKey = content
        layoutAnchorKey = key
        layout = TranscriptLayoutBuilder.build(tokens: session.scriptTokens, width: width,
                                               anchor: anchored, measurer: measurer)
        currentWord = session.currentWord
        cancelInlineEdit()

        // The scroll view's clip view sets our width; we set our own height. Fill at least
        // the visible area so clicks below the text still land on us.
        let minHeight = enclosingScrollView?.contentSize.height ?? 0
        let height = max(layout.height, minHeight)
        if frame.height != height { super.setFrameSize(NSSize(width: width, height: height)) }
        needsDisplay = true
        placeSelectionPopup()           // the words may have moved
    }

    // MARK: Geometry helpers

    /// The highlight rectangle of a word (a little wider than the glyphs, as in the mockup).
    func highlightRect(ofBox box: TranscriptBox) -> CGRect {
        box.frame.insetBy(dx: -2, dy: 0)
    }

    private func invalidateWord(_ id: WordID?) {
        guard let id, let i = layout.boxOfWord[id] else { return }
        // A few points of slack for the underline and anti-aliasing.
        setNeedsDisplay(highlightRect(ofBox: layout.boxes[i]).insetBy(dx: -3, dy: -4))
    }

    /// During playback, keep the current word on screen: when it leaves the visible area,
    /// scroll so its line sits about a third of the way down.
    private func scrollWordIntoView(_ id: WordID?) {
        guard let id, let i = layout.boxOfWord[id], let clip = enclosingScrollView?.contentView else { return }
        let frame = layout.boxes[i].frame
        let visible = clip.documentVisibleRect.insetBy(dx: 0, dy: 30)
        guard !visible.contains(frame) else { return }
        let targetY = max(0, min(frame.minY - clip.bounds.height / 3, bounds.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: 0, y: targetY))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Selected words as a range of play-order indices.
    var selectedOrderRange: ClosedRange<Int>? {
        guard case .words(let a, let b) = session.selection,
              let i = layout.orderOfWord[a], let j = layout.orderOfWord[b] else { return nil }
        return min(i, j)...max(i, j)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Dynamic NSColors resolve against the current drawing appearance, which AppKit sets
        // to this view's effective appearance while `draw` runs, so light/dark just work.
        Theme.contentBackground.setFill()
        dirtyRect.fill()

        let range = layout.boxIndices(in: dirtyRect)
        guard !range.isEmpty else { return }
        let boxes = layout.boxes
        let selected = selectedOrderRange
        let anchored = layoutAnchorKey

        // 1. Word selection and anchor underline: one rounded band per line, spanning from the
        //    first to the last selected word on that line.
        var selectionBands: [Int: CGRect] = [:]
        var anchorBands: [Int: CGRect] = [:]
        for i in range {
            guard case .word(let id, _, _, let order) = boxes[i].kind else { continue }
            let line = boxes[i].line
            if let selected, selected.contains(order) {
                selectionBands[line] = selectionBands[line].map { $0.union(boxes[i].frame) } ?? boxes[i].frame
            }
            if let anchored, anchored.words.contains(id) {
                anchorBands[line] = anchorBands[line].map { $0.union(boxes[i].frame) } ?? boxes[i].frame
            }
        }
        if !selectionBands.isEmpty {
            // Brighter when we have keyboard focus, greyer otherwise (standard macOS behaviour).
            let focused = window?.firstResponder === self && window?.isKeyWindow == true
            (focused ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).setFill()
            for band in selectionBands.values {
                NSBezierPath(roundedRect: band.insetBy(dx: -3, dy: -1), xRadius: 3, yRadius: 3).fill()
            }
        }

        // 2. Current word: accent fill with a 2 pt accent underline inside the bottom.
        if let current = currentWord, let i = layout.boxOfWord[current], range.contains(i), editingWord != current {
            let rect = highlightRect(ofBox: boxes[i])
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            Theme.accentFill.setFill()
            path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            Theme.accent.setFill()
            CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 3. Everything else, box by box.
        let wordAttrs: [NSAttributedString.Key: Any] = [.font: layout.fonts.body, .foregroundColor: Theme.label]
        for i in range {
            let box = boxes[i]
            guard box.frame.intersects(dirtyRect.insetBy(dx: -4, dy: -4)) else { continue }
            switch box.kind {
            case .word(let id, let text, _, _):
                if id == editingWord { continue }     // the inline edit field sits on top
                (text as NSString).draw(at: box.frame.origin, withAttributes: wordAttrs)
            case .gap(let afterWord, _, let label):
                drawGapPill(box.frame, label: label, selected: session.selection == .gap(afterWord: afterWord))
            case .cut:
                Theme.cutMarker.setFill()
                NSBezierPath(roundedRect: box.frame, xRadius: 1.5, yRadius: 1.5).fill()
            case .languageTag(let language, let inline):
                drawTag(language.tag, in: box.frame, font: inline ? layout.fonts.inlineTag : layout.fonts.tag,
                        radius: inline ? 3 : 4)
            case .timecode(let tc):
                (tc as NSString).draw(at: box.frame.origin,
                                      withAttributes: [.font: layout.fonts.timecode, .foregroundColor: Theme.secondaryLabel])
            case .anchorChip(let kind):
                drawChip(kind, in: box.frame)
            case .divider(let title):
                drawDivider(title, in: box.frame)
            case .transcribing(let progress):
                drawTranscribing(progress, in: box.frame)
            }
        }

        // 4. Anchor underline in the layer colour, 1 pt below the word boxes.
        if let anchored, !anchorBands.isEmpty {
            Theme.layer(anchored.kind).stroke.setFill()
            for band in anchorBands.values {
                CGRect(x: band.minX, y: band.maxY + 1, width: band.width, height: 2).fill()
            }
        }
    }

    private func drawGapPill(_ frame: CGRect, label: String, selected: Bool) {
        let path = NSBezierPath(roundedRect: frame, xRadius: 9.5, yRadius: 9.5)
        (selected ? Theme.accentFill : Theme.separatorSubtle).setFill()
        path.fill()
        if selected {
            Theme.accent.setStroke()
            path.lineWidth = 1
            NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: layout.fonts.timecode,
                                                    .foregroundColor: selected ? Theme.accent : Theme.secondaryLabel]
        drawCentered(label, in: frame, attributes: attrs)
    }

    private func drawTag(_ text: String, in frame: CGRect, font: NSFont, radius: CGFloat) {
        let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        path.lineWidth = 1
        Theme.separator.setStroke()
        path.stroke()
        drawCentered(text, in: frame, attributes: [.font: font, .kern: 0.4, .foregroundColor: Theme.secondaryLabel])
    }

    private func drawChip(_ kind: LayerKind, in frame: CGRect) {
        let colors = Theme.layer(kind)
        colors.stroke.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4).fill()
        drawCentered(Theme.letter(kind), in: frame, attributes: [.font: layout.fonts.chip, .foregroundColor: colors.onSolid])
    }

    private func drawDivider(_ title: String, in frame: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: layout.fonts.caption, .foregroundColor: Theme.secondaryLabel]
        let size = (title as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = 13, gap: CGFloat = 10
        let contentWidth = iconSize + 6 + ceil(size.width)
        let startX = frame.midX - contentWidth / 2
        let midY = frame.midY

        Theme.separator.setFill()
        CGRect(x: frame.minX, y: midY, width: max(0, startX - gap - frame.minX), height: 1).fill()
        let endX = startX + contentWidth + gap
        CGRect(x: endX, y: midY, width: max(0, frame.maxX - endX), height: 1).fill()

        if let icon = Self.symbol("film", size: 11, color: Theme.secondaryLabel) {
            icon.draw(in: CGRect(x: startX, y: midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
        }
        (title as NSString).draw(at: CGPoint(x: startX + iconSize + 6, y: midY - size.height / 2), withAttributes: attrs)
    }

    private func drawTranscribing(_ progress: Double, in frame: CGRect) {
        // Progress ring: a grey track and an accent arc from 12 o'clock.
        let ring = CGRect(x: frame.minX + 1, y: frame.minY + 7, width: 12, height: 12)
        let track = NSBezierPath(ovalIn: ring)
        track.lineWidth = 2
        Theme.separator.setStroke()
        track.stroke()
        let arc = NSBezierPath()
        let center = CGPoint(x: ring.midX, y: ring.midY)
        // Flipped view: angles run clockwise, and -90° is 12 o'clock.
        arc.appendArc(withCenter: center, radius: 6, startAngle: -90, endAngle: -90 + 360 * max(0.02, progress), clockwise: false)
        arc.lineWidth = 2
        arc.lineCapStyle = .round
        Theme.accent.setStroke()
        arc.stroke()

        let text = progress < 0
            ? "Not transcribed yet · you can already play and split the video"
            : "Transcribing… \(Int((progress * 100).rounded()))% · you can already play and cut the video"
        let attrs: [NSAttributedString.Key: Any] = [.font: layout.fonts.transcribing, .foregroundColor: Theme.secondaryLabel]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: ring.maxX + 8, y: ring.midY - size.height / 2), withAttributes: attrs)

        Theme.separatorSubtle.setFill()
        var y = frame.minY + 6 + 14 + 9
        for fraction in [0.92, 0.78, 0.54] {
            NSBezierPath(roundedRect: CGRect(x: frame.minX, y: y, width: frame.width * fraction, height: 10),
                         xRadius: 5, yRadius: 5).fill()
            y += 19
        }
    }

    private func drawCentered(_ text: String, in frame: CGRect, attributes: [NSAttributedString.Key: Any]) {
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2)
        (text as NSString).draw(at: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), withAttributes: attributes)
    }

    /// An SF Symbol tinted for drawing (symbols are template images, so we tint a copy).
    static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    // The selection colour depends on focus, so redraw when focus comes or goes.
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
