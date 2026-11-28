import AppKit
import EditorCore

/// What was copied last with ⌘C on layer items (QUICK-001). Shared by every open project, so
/// items can be pasted into another project too. It's kept inside the app, not on the system
/// clipboard, so copying items doesn't replace text copied in other apps.
@MainActor
enum ItemClipboard {
    static var fragment: Fragment?
}

/// Copy, cut and paste of several layer items at once (QUICK-001), pasted again and again at
/// new playhead positions without copying again (QUICK-007).
extension EditorSession {
    var canCopyItems: Bool { !selectedItemIDs.isEmpty }
    var canPasteItems: Bool { ItemClipboard.fragment != nil }

    /// The selected items as a fragment. Files that live inside this project (collected or
    /// recorded) are given their full path, so the fragment also works in other projects.
    func selectedFragment() -> Fragment? {
        guard var fragment = Fragment(items: selectedItemIDs, resolved: resolved, project: project) else { return nil }
        if let packageURL {
            for i in fragment.parts.indices {
                guard let source = fragment.parts[i].source else { continue }
                if case .referenced = source.location { continue }
                if let url = MediaFiles.url(for: source, package: packageURL) {
                    fragment.parts[i].source?.location = .referenced(path: url.path, bookmark: nil)
                }
            }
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
        return true
    }

    /// ⌘X on items: copies them, then deletes them.
    func cutItems() {
        let ids = selectedItemIDs
        guard copyItems() else { return }
        perform(.deleteItems(videoID, Array(ids)), label: ids.count == 1 ? "Cut item" : "Cut \(ids.count) items")
        selection = .none
    }

    /// ⌘V: the copied items at the playhead, with the same timing between them. The pasted
    /// items are selected, so they can be moved or deleted straight away.
    func pasteItems() {
        guard let fragment = ItemClipboard.fragment else { return }
        let first = fragment.parts[0]
        let name = first.source?.name ?? first.item.label        // a file's name, not its id
        let label = fragment.parts.count == 1 ? "Paste \(name)" : "Paste \(fragment.parts.count) items"
        insertFragment(fragment, at: playhead, label: label)
    }

    /// Puts a fragment into the video at `time` (or fitted to `range`) as one edit, and
    /// selects what was added. Shared by paste and combos.
    @discardableResult
    func insertFragment(_ fragment: Fragment, at time: Double, fitting range: TimeRange? = nil,
                        comboName: String? = nil, label: String) -> [ItemID] {
        let (ops, ids) = fragment.pasteOperations(into: project, video: videoID, at: time, fitting: range,
                                                  group: comboName == nil ? nil : GroupID(), comboName: comboName)
        guard !ops.isEmpty else { return [] }
        perform(ops, label: label)
        let added = Set(ids.filter { video.item($0) != nil })
        if !added.isEmpty { select(items: added) }
        return ids
    }
}

extension EditorSession {
    /// A click on an item in the preview: selects it, or with ⇧ or ⌘ held adds it to the
    /// selected items (or takes it out).
    func tapItem(_ id: ItemID) {
        if !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty { toggleSelected(id) }
        else { selection = .item(id) }
    }
}
