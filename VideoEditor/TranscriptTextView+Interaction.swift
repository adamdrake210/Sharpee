import AppKit
import SwiftUI
import EditorCore

/// Mouse, keyboard, inline word editing and the cut-marker popover for the transcript body
/// (handoff §3.3 "Editing model", §6, §8). One mode: click to seek, drag/shift-click to select,
/// Delete cuts, Enter/double-click corrects text.
extension TranscriptTextView {

    // MARK: Hit-testing

    /// The box under a point. Small widgets get a few points of slack so they're easy to hit.
    func boxIndex(at point: CGPoint) -> Int? {
        let range = layout.boxIndices(in: CGRect(x: 0, y: point.y, width: 1, height: 1))
        var best: Int?
        for i in range {
            let box = layout.boxes[i]
            var hit = box.frame
            switch box.kind {
            case .cut: hit = hit.insetBy(dx: -5, dy: -5)
            case .word: hit = hit.insetBy(dx: -3, dy: -4)   // covers the space between words
            default: break
            }
            if hit.contains(point) { best = i; if case .cut = box.kind { break } }
        }
        return best
    }

    /// The play-order index of the word nearest a point (for drag-selecting past line ends).
    func nearestWordOrder(at point: CGPoint) -> Int? {
        let L = layout.metrics.lineHeight
        let range = layout.boxIndices(in: CGRect(x: 0, y: point.y - L, width: 1, height: 2 * L))
        var best: (order: Int, distance: CGFloat)?
        for i in range {
            guard case .word(_, _, _, let order) = layout.boxes[i].kind else { continue }
            let f = layout.boxes[i].frame
            let rowTop = layout.boxes[i].rowTop
            // Same line → horizontal distance; other lines count as much further away.
            let dy: CGFloat = (point.y >= rowTop && point.y < rowTop + L) ? 0 : abs(point.y - f.midY) * 10
            let dx: CGFloat = point.x < f.minX ? f.minX - point.x : (point.x > f.maxX ? point.x - f.maxX : 0)
            let d = dx + dy
            if best == nil || d < best!.distance { best = (order, d) }
        }
        if let best { return best.order }
        // Above or below all text: clamp to the first/last word.
        guard !layout.words.isEmpty else { return nil }
        return point.y < layout.height / 2 ? 0 : layout.words.count - 1
    }

    func wordTime(_ id: WordID) -> TimeRange? {
        guard let i = layout.boxOfWord[id], case .word(_, _, let time, _) = layout.boxes[i].kind else { return nil }
        return time
    }

    /// Sets a word selection (in play order) and moves the playhead to its start.
    func selectWords(_ a: Int, _ b: Int, seek: Bool) {
        let first = layout.words[min(a, b)], last = layout.words[max(a, b)]
        let selection = Selection.words(from: first, through: last)
        // Only store real changes: every store makes all panes that show the selection
        // (preview, inspector, timeline) update, and a drag sends dozens of events a second.
        if selection != session.selection {
            session.selection = selection
            // Repaint now, in this mouse event, instead of on the next turn of the main
            // queue (when the observer would get to it), so the band follows the pointer.
            syncWithSession()
        }
        if seek, let t = wordTime(first) { session.seek(to: t.start) }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)      // also ends any inline edit (commits it)
        session.focusedPane = .transcript
        closeCutPopover()
        hideSelectionPopup()
        didDrag = false
        isTrackingWordClick = false

        let point = convert(event.locationInWindow, from: nil)
        guard let i = boxIndex(at: point) else {
            if case .words = session.selection { session.selection = .none }
            // Allow dragging a selection that starts in the margin.
            if let order = nearestWordOrder(at: point) { dragAnchorWord = layout.words[order]; isTrackingWordClick = true; didDrag = true }
            return
        }
        switch layout.boxes[i].kind {
        case .word(let id, _, _, let order):
            if event.clickCount == 2 {
                beginInlineEdit(id)
                return
            }
            if event.modifierFlags.contains(.shift) {
                // Extend from the existing anchor (or the current word) to here.
                var anchorID = currentWord ?? id
                if case .words(let a, _) = session.selection { anchorID = dragAnchorWord ?? a }
                let anchorOrder = layout.orderOfWord[anchorID] ?? order
                selectWords(anchorOrder, order, seek: true)
                showSelectionPopup()
                return
            }
            dragAnchorWord = id
            isTrackingWordClick = true
        case .gap(let afterWord, _, _):
            session.selection = .gap(afterWord: afterWord)
        case .cut(let marker):
            session.restore(marker)
        case .languageTag(let language, _):
            // Switches the stretch it labels (up to the next tag) to the other language.
            session.switchLanguage(of: wordsLabelled(byTagAt: i), from: language)
        case .anchorChip, .timecode, .divider, .transcribing:
            break
        }
    }

    /// The words after the language tag at box `i`, up to the next tag.
    func wordsLabelled(byTagAt i: Int) -> [WordID] {
        var words: [WordID] = []
        for box in layout.boxes[(i + 1)...] {
            if case .languageTag = box.kind { break }
            if case .word(let id, _, _, _) = box.kind { words.append(id) }
        }
        return words
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingWordClick, let anchor = dragAnchorWord, let anchorOrder = layout.orderOfWord[anchor] else { return }
        autoscroll(with: event)       // scrolls the clip view when dragging past the edge
        let point = convert(event.locationInWindow, from: nil)
        guard let order = nearestWordOrder(at: point) else { return }
        if order != anchorOrder || didDrag {
            didDrag = true
            selectWords(anchorOrder, order, seek: false)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingWordClick else { return }
        isTrackingWordClick = false
        if didDrag {
            // Selecting words puts the playhead at the start of the selection.
            if let range = selectedOrderRange, let t = wordTime(layout.words[range.lowerBound]) {
                session.seek(to: t.start)
            }
            showSelectionPopup()
        } else if let id = dragAnchorWord, let t = wordTime(id) {
            // A plain click: move the playhead to the word, select nothing.
            session.selection = .none
            session.seek(to: t.start)
        }
    }

    // MARK: Hover (cut-marker popover and cursor)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // .inVisibleRect: the area follows the visible part of the view as it scrolls.
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let i = boxIndex(at: point)
        let kind = i.map { layout.boxes[$0].kind }

        switch kind {
        case .cut?, .gap?: NSCursor.pointingHand.set()
        default: NSCursor.arrow.set()
        }

        if case .cut(let marker)? = kind, let i {
            guard hoveredCutBox != i else { return }
            hoveredCutBox = i
            closeCutPopover()
            // A short delay so sweeping the mouse across the text doesn't flash popovers.
            let work = DispatchWorkItem { [weak self] in self?.showCutPopover(marker, boxIndex: i) }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        } else if hoveredCutBox != nil {
            hoveredCutBox = nil
            closeCutPopover()
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        hoverWork?.cancel()
        hoveredCutBox = nil
        // The mouse may be heading into the popover (to press Restore): keep it if so.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let popover = self.cutPopover, let w = popover.contentViewController?.view.window else { return }
            if !w.frame.contains(NSEvent.mouseLocation) { self.closeCutPopover() }
        }
    }

    func showCutPopover(_ marker: CutMarker, boxIndex i: Int) {
        guard window != nil, i < layout.boxes.count else { return }
        let popover = NSPopover()
        popover.behavior = .semitransient       // closes on clicks elsewhere
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: TranscriptCutPopover(
            marker: marker,
            onRestore: { [weak self] in self?.closeCutPopover(); self?.session.restore(marker) },
            onLeave: { [weak self] in self?.closeCutPopover() }))
        // Flipped view: .minY is the top edge, so the popover appears above the marker.
        popover.show(relativeTo: layout.boxes[i].frame.insetBy(dx: -4, dy: 0), of: self, preferredEdge: .minY)
        cutPopover = popover
    }

    func closeCutPopover() {
        hoverWork?.cancel()
        hoverWork = nil
        cutPopover?.close()
        cutPopover = nil
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        hideSelectionPopup()                  // any key: it's done its job (or isn't wanted)
        // Single-key shortcuts only; anything with ⌘/⌃/⌥ goes up the responder chain (menus).
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event); return
        }
        switch event.keyCode {
        case 51, 117:                         // Backspace, forward Delete: cut the selected words
            if case .words = session.selection { session.deleteSelection() } else { NSSound.beep() }
        case 36, 76:                          // Return, keypad Enter: correct a word
            if case .words(let a, let b) = session.selection, a == b { beginInlineEdit(a) }
            else if case .words = session.selection { NSSound.beep() }
            else if let w = currentWord { beginInlineEdit(w) }
        case 53:                              // Escape
            session.selection = .none
        case 49:                              // Space
            session.togglePlay()
        default:
            // J K L S C T M Z ; (shared with the timeline: EditorSession+Shortcuts.swift).
            if let key = event.charactersIgnoringModifiers, session.handleShortcutKey(key) { return }
            super.keyDown(with: event)
        }
    }

    /// ⌘C with a word selection copies the words; with layer items selected (e.g. clicked in
    /// the preview) it copies the items. `copy(_:)` is what Edit ▸ Copy sends to the first
    /// responder; `performKeyEquivalent` is a fallback if no menu item handles ⌘C.
    @objc func copy(_ sender: Any?) {
        if session.canCopyItems { session.copyItems(); return }
        guard case .words(let a, let b) = session.selection else { NSSound.beep(); return }
        let text = session.plainText(from: a, through: b)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Edit ▸ Select All (⌘A) while the transcript has focus: every word.
    override func selectAll(_ sender: Any?) {
        session.selectAllWords()
        syncWithSession()
        showSelectionPopup()
    }

    /// ⌘X / ⌘V: copied layer items, cut or pasted at the playhead (QUICK-001). Words aren't
    /// pasted: the transcript is what was said.
    @objc func cut(_ sender: Any?) { session.cutItems() }
    @objc func paste(_ sender: Any?) { session.pasteItems() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers == "c", case .words = session.selection {
            copy(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Inline word correction

    /// Puts a text field over the word. Return commits via `session.correct` (text only), or
    /// cuts the word if the field was emptied. Escape cancels, clicking elsewhere commits.
    func beginInlineEdit(_ id: WordID) {
        guard let i = layout.boxOfWord[id], case .word(_, let text, _, _) = layout.boxes[i].kind else { return }
        cancelInlineEdit()
        closeCutPopover()
        hideSelectionPopup()
        let box = layout.boxes[i]

        let field = NSTextField(string: text)
        field.font = layout.fonts.body
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = Theme.controlBackground
        field.textColor = Theme.label
        field.focusRingType = .exterior
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityLabel("Correct word")
        let width = max(box.frame.width + 40, 90)
        field.frame = CGRect(x: box.frame.minX - 3, y: box.frame.minY - 1, width: width, height: box.frame.height + 2)
        addSubview(field)

        editingWord = id
        editField = field
        setNeedsDisplay(box.frame.insetBy(dx: -6, dy: -6))
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func commitInlineEdit() {
        guard let id = editingWord, let field = editField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let original: String? = layout.boxOfWord[id].flatMap {
            if case .word(_, let t, _, _) = layout.boxes[$0].kind { return t } else { return nil }
        }
        tearDownInlineEdit()
        window?.makeFirstResponder(self)
        if text.isEmpty { session.cutWord(id) }          // emptied: cut the word
        else if text != original { session.correct(id, to: text) }
    }

    func cancelInlineEdit() {
        guard editingWord != nil else { return }
        let refocus = window?.firstResponder === editField?.currentEditor()
        tearDownInlineEdit()
        if refocus { window?.makeFirstResponder(self) }
    }

    private func tearDownInlineEdit() {
        // Clear state first: removing the field ends editing, which calls back into
        // controlTextDidEndEditing, and that must then do nothing.
        let field = editField
        let id = editingWord
        editingWord = nil
        editField = nil
        field?.delegate = nil
        field?.removeFromSuperview()
        if let id, let i = layout.boxOfWord[id] { setNeedsDisplay(layout.boxes[i].frame.insetBy(dx: -6, dy: -6)) }
    }
}

extension TranscriptTextView: NSTextFieldDelegate {
    /// Return and Escape arrive as "commands" from the field editor.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitInlineEdit(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelInlineEdit(); return true
        default:
            return false
        }
    }

    /// Focus left the field (clicked elsewhere): keep what was typed.
    func controlTextDidEndEditing(_ obj: Notification) {
        commitInlineEdit()
    }
}

/// Right-click on selected words: captions, subtitles, recording, volume (the selection
/// popup, QUICK-009, has the most common of these one click away).
extension TranscriptTextView {
    override func menu(for event: NSEvent) -> NSMenu? {
        guard session.canAddCaptions else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Add Captions", action: #selector(addCaptionsFromMenu(_:)), keyEquivalent: "")
        for language in SpokenLanguages.subtitleLanguages() {
            let item = menu.addItem(withTitle: "Add \(language.name) Subtitles", action: #selector(addSubtitlesFromMenu(_:)), keyEquivalent: "")
            item.representedObject = language.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Record Screen over This…", action: #selector(recordScreenOverFromMenu(_:)), keyEquivalent: "")
        // LIB-004: this stretch, as it looks, into the library for every project.
        menu.addItem(withTitle: "Save to Library…", action: #selector(saveToLibraryFromMenu(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Add to Vocabulary", action: #selector(addToVocabularyFromMenu(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        // The sound of the selected words (AUD-001): muted or quieter, nothing cut.
        addVolumeItems(to: menu, target: self, action: #selector(volumeFromMenu(_:)))
        // Faster or slower, or the picture held still where the selection starts.
        addSpeedItems(to: menu, target: self, action: #selector(speedFromMenu(_:)))
        if let start = session.selectedTimeRange?.start {
            addFreezeItems(to: menu, at: start, target: self, action: #selector(freezeFromMenu(_:)))
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    @objc func addCaptionsFromMenu(_ sender: Any?) { session.addCaptionsToSelection() }
    @objc func addToVocabularyFromMenu(_ sender: Any?) { session.addSelectionToVocabulary() }
    @objc func recordScreenOverFromMenu(_ sender: Any?) { session.recordScreenOverSelection() }
    @objc func saveToLibraryFromMenu(_ sender: Any?) {
        if let range = session.selectedWordsTime { session.askToSaveToLibrary(range) }
    }
    @objc func volumeFromMenu(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { session.setSelectionVolume(v) }
    }
    @objc func speedFromMenu(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { session.setSpeed(v) }
    }
    @objc func freezeFromMenu(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [Double], v.count == 2 else { return }
        session.seek(to: v[0])
        session.insertFreeze(seconds: v[1])
    }
    @objc func addSubtitlesFromMenu(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        session.addCaptionsToSelection(translateTo: Language(rawValue: code))
    }
}

extension TranscriptTextView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            if case .words = session.selection { return true }
            return session.canCopyItems
        }
        if item.action == #selector(cut(_:)) { return session.canCopyItems }
        if item.action == #selector(paste(_:)) { return session.canPasteItems }
        return true
    }
}

/// Hover popover for a cut marker: the removed words, their duration and Restore.
struct TranscriptCutPopover: View {
    let marker: CutMarker
    let onRestore: () -> Void
    let onLeave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cut · \(String(format: "%.1f", marker.duration)) s")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Theme.secondaryLabel))
            Text("“\(marker.removedText)”")
                .font(.system(size: 13))
                .strikethrough(false)
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button("Restore", action: onRestore)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .onHover { inside in if !inside { onLeave() } }
    }
}
