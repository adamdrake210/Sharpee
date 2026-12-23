import AppKit
import EditorCore

/// Edit ▸ Copy / Cut / Paste (⌘C ⌘X ⌘V) when the timeline has focus: the selected layer
/// items, pasted at the playhead (QUICK-001, QUICK-007). The menu sends these to the focused
/// view; the transcript does the same for items (and copies words as text).
extension TimelineView: NSMenuItemValidation {
    @objc func copy(_ sender: Any?) { if !session.copyItems() { NSSound.beep() } }
    @objc func cut(_ sender: Any?) { session.cutItems() }
    @objc func paste(_ sender: Any?) { session.pasteItems() }
    @objc func deleteFromMenu(_ sender: Any?) { session.deleteSelection() }
    @objc func saveComboFromMenu(_ sender: Any?) { session.askToSaveCombo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): session.canCopyItems
        case #selector(paste(_:)): session.canPasteItems
        case #selector(moveLayerFromMenu(_:)):
            if let (id, move) = item.representedObject as? (LayerID, EditOperation.StackMove) {
                session.canMoveLayer(id, move)
            } else { false }
        default: true
        }
    }

    /// Right-click on a layer item: Copy, Cut, Paste and Delete. Right-clicking an item that
    /// isn't selected selects it first; one of several selected items keeps them all.
    func itemMenu(for id: ItemID, at time: Double) -> NSMenu {
        if !session.isSelected(id) { session.selection = .item(id) }
        let count = session.selectedItemIDs.count
        let what = count == 1 ? "" : " \(count) Items"
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy" + what, action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Cut" + what, action: #selector(cut(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste at Playhead", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Save as Combo…", action: #selector(saveComboFromMenu(_:)), keyEquivalent: "")
        // A sound or video (a take, a voiceover) can be cut in two where it was clicked, or
        // under the playhead.
        if count == 1, let item = session.video.layers.lazy.flatMap(\.items).first(where: { $0.id == id }) {
            if session.resolved.split(item, at: time) != nil {
                let here = menu.addItem(withTitle: "Split Here", action: #selector(splitHereFromMenu(_:)), keyEquivalent: "")
                here.representedObject = (id, time)
            }
            if abs(session.playhead - time) > 0.05, session.resolved.split(item, at: session.playhead) != nil {
                menu.addItem(withTitle: "Split at Playhead", action: #selector(splitItemFromMenu(_:)), keyEquivalent: "")
            }
        }
        // An image or video file can go into the library for every project (LIB-007, LIB-004).
        if count == 1, session.libraryFile(for: id) != nil {
            menu.addItem(withTitle: "Add to Library", action: #selector(addToLibraryFromMenu(_:)), keyEquivalent: "")
        }
        // Move Forward / Move Back: the item's whole layer, as in Descript (QUICK-010).
        if count == 1, let layer = session.video.item(id)?.layer, !layer.kind.isAudio {
            menu.addItem(.separator())
            addStackItems(for: layer.id, to: menu)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete" + what, action: #selector(deleteFromMenu(_:)), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    @objc func splitItemFromMenu(_ sender: NSMenuItem) { session.splitSelectedItemAtPlayhead() }

    @objc func splitHereFromMenu(_ sender: NSMenuItem) {
        guard let (id, time) = sender.representedObject as? (ItemID, Double) else { return }
        session.splitItem(id, at: time)
    }

    @objc func addToLibraryFromMenu(_ sender: NSMenuItem) {
        guard case .item(let id) = session.selection else { return }
        session.addToLibrary(id)
    }
}
