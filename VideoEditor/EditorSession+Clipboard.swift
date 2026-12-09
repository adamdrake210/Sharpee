import AppKit
import EditorCore

/// What was copied last with ⌘C on layer items (QUICK-001). Shared by every open project, so
/// items can be pasted into another project too. It's kept inside the app, not on the system
/// clipboard, so copying items doesn't replace text copied in other apps.
@MainActor
enum ItemClipboard {
    static var fragment: Fragment?
    /// The system clipboard's change count when `fragment` was copied: if it has changed since,
    /// something newer was copied in another app (or a screenshot taken), and ⌘V pastes that.
    static var pasteboardChange = 0
}

/// Copy, cut and paste of several layer items at once (QUICK-001), pasted again and again at
/// new playhead positions without copying again (QUICK-007).
extension EditorSession {
    var canCopyItems: Bool { !selectedItemIDs.isEmpty || !selectedSceneIDs.isEmpty }
    var canPasteItems: Bool { ItemClipboard.fragment != nil || clipboardHasMedia }

    /// The selected items as a fragment. Files that live inside this project (collected or
    /// recorded) are given their full path, so the fragment also works in other projects.
    func selectedFragment() -> Fragment? {
        guard var fragment = Fragment(items: selectedItemIDs, scenes: selectedSceneIDs,
                                      resolved: resolved, project: project) else { return nil }
        if let packageURL {
            func fullPath(_ source: inout SourceMedia) {
                if case .referenced = source.location { return }
                if source.isBlank { return }
                if let url = MediaFiles.url(for: source, package: packageURL) {
                    source.location = .referenced(path: url.path, bookmark: nil)
                }
            }
            for i in fragment.parts.indices { if fragment.parts[i].source != nil { fullPath(&fragment.parts[i].source!) } }
            for i in fragment.scenes.indices { for j in fragment.scenes[i].sources.indices { fullPath(&fragment.scenes[i].sources[j]) } }
        }
        return fragment
    }

    /// ⌘C on items. Returns false if there was nothing that can be copied.
    @discardableResult
    func copyItems() -> Bool {
        guard let fragment = selectedFragment() else {
            if canCopyItems { lastError = "Captions can't be copied: they belong to the words they caption." }
            return false
        }
        ItemClipboard.fragment = fragment
        ItemClipboard.pasteboardChange = NSPasteboard.general.changeCount
        return true
    }

    /// ⌘X on items: copies them, then deletes them.
    func cutItems() {
        guard copyItems() else { return }
        deleteSelection()
    }

    /// ⌘V: the copied items at the playhead, with the same timing between them. The pasted
    /// items are selected, so they can be moved or deleted straight away.
    /// With an image or media files copied on the Mac since (OVL-004), those are pasted instead.
    func pasteItems() {
        if clipboardIsNewer, pasteFromSystemClipboard() { return }
        guard let fragment = ItemClipboard.fragment else { return }
        let count = fragment.parts.count + fragment.scenes.count
        var label = "Paste \(count) items"
        if count == 1, let first = fragment.parts.first {
            label = "Paste \(first.source?.name ?? first.item.label)"      // a file's name, not its id
        } else if count == 1 {
            label = "Paste scene"
        }
        insertFragment(fragment, at: playhead, label: label)
    }

    /// Puts a fragment into the video at `time` (or fitted to `range`) as one edit, and
    /// selects what was added. Shared by paste and combos.
    @discardableResult
    func insertFragment(_ fragment: Fragment, at time: Double, fitting range: TimeRange? = nil,
                        comboName: String? = nil, label: String) -> [ItemID] {
        let paste = fragment.pasteOperations(into: project, video: videoID, at: time, fitting: range,
                                             group: comboName == nil ? nil : GroupID(), comboName: comboName)
        guard !paste.ops.isEmpty else { return [] }
        perform(paste.ops, label: label)
        // Select what was added (if the edit went through).
        let items = Set(paste.items.filter { video.item($0) != nil })
        let scenes = Set(paste.scenes.filter { id in video.spine.contains { $0.id == id } })
        select(items: items, scenes: scenes)
        if !scenes.isEmpty { seek(to: paste.start) }
        return paste.items
    }
}

extension EditorSession {
    /// A click on an item in the preview: selects it, or with ⇧ or ⌘ held adds it to the
    /// selected items (or takes it out). Clicking the item that's already selected deselects it.
    func tapItem(_ id: ItemID,
                 adding: Bool = !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty) {
        if adding { toggleSelected(id) }
        else if case .item(id) = selection { selection = .none }
        else { selection = .item(id) }
    }

    /// Deselects any selected layer items and scenes (a click on an empty part of the
    /// timeline), so their boxes leave the preview. Other selections (words, a range) stay.
    func deselectItems() {
        switch selection {
        case .item, .items: selection = .none
        default: break
        }
    }
}
