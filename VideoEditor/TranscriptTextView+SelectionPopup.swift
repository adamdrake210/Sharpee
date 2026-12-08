import AppKit
import SwiftUI
import EditorCore

/// Showing and placing the selection popup (QUICK-009) over selected words.
///
/// It appears when a selection is made with the mouse (a drag or a shift-click), so it never
/// pops up while keys are being pressed, and goes away when the selection changes, on the
/// next click or key press, or once one of its actions is used. It's a subview of the
/// transcript (not an NSPopover or a window), so it scrolls with the words and the transcript
/// keeps keyboard focus: T, C, Z and the rest still work while it's showing.
extension TranscriptTextView {
    /// Shows the popup over the current word selection (or hides it if there's none).
    func showSelectionPopup() {
        guard case .words = session.selection, editingWord == nil else { hideSelectionPopup(); return }
        let popup = selectionPopup ?? {
            let host = NSHostingView(rootView: SelectionPopup(session: session, willAct: { [weak self] in
                guard let self else { return }
                self.hideSelectionPopup()
                self.window?.makeFirstResponder(self)
            }))
            host.setAccessibilityLabel("Actions for the selected words")
            addSubview(host)
            selectionPopup = host
            return host
        }()
        popupSelection = session.selection
        popup.isHidden = false
        placeSelectionPopup()
    }

    func hideSelectionPopup() {
        popupSelection = nil
        selectionPopup?.isHidden = true
    }

    /// Above the first selected line, starting where the selection starts; below the last line
    /// when there's no room above in the visible part. Called again after a re-layout.
    func placeSelectionPopup() {
        guard let popup = selectionPopup, !popup.isHidden, case .words(let a, let b) = session.selection,
              let i = layout.boxOfWord[a], let j = layout.boxOfWord[b] else { return }
        let size = popup.fittingSize
        let first = layout.boxes[min(i, j)], last = layout.boxes[max(i, j)]
        let visible = visibleRect
        var y = first.rowTop - size.height - 4
        if y < visible.minY + 2 { y = last.frame.maxY + 6 }
        let x = min(max(first.frame.minX - 6, visible.minX + 4), max(visible.minX + 4, visible.maxX - size.width - 4))
        popup.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The selection changed from elsewhere (or was cleared): the popup no longer fits it.
    func hideSelectionPopupIfStale() {
        guard let shown = popupSelection, shown != session.selection else { return }
        hideSelectionPopup()
    }
}
