import AppKit
import Observation
import EditorCore

/// Combos (FLOW-001), shared by every project: kept in the app's preferences as JSON, like
/// the vocabulary. The library lists them in this order; the first nine get ⌃1…⌃9.
@MainActor
@Observable
final class ComboStore {
    static let shared = ComboStore()
    private static let key = "Combos"

    private(set) var combos: [Combo] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Combo].self, from: data) {
            combos = saved
        }
        addEndCardOnce()
    }

    /// The end card was once a setting (Settings ▸ General ▸ End card). The first time this
    /// version runs, it becomes the combo "End Card", made from those settings, so it can be
    /// inserted anywhere and changed like any combo. Only once: a deleted combo stays deleted.
    private func addEndCardOnce() {
        let done = "EndCardComboMade"
        guard !UserDefaults.standard.bool(forKey: done) else { return }
        if !combos.contains(where: { $0.name == EndCard.comboName }), let combo = EndCardRenderer.makeCombo(from: EndCardStore.card) {
            combos.append(combo)
            save()
        }
        UserDefaults.standard.set(true, forKey: done)
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(combos), forKey: Self.key)
    }

    func combo(_ id: UUID) -> Combo? { combos.first { $0.id == id } }

    /// ⌃1…⌃9: the combo in that place in the list.
    func hotkey(for id: UUID) -> Int? {
        combos.firstIndex { $0.id == id }.flatMap { $0 < 9 ? $0 + 1 : nil }
    }

    func add(_ combo: Combo) { combos.append(combo); save() }

    func update(_ id: UUID, _ change: (inout Combo) -> Void) {
        guard let i = combos.firstIndex(where: { $0.id == id }) else { return }
        change(&combos[i])
        save()
    }

    func delete(_ id: UUID) { combos.removeAll { $0.id == id }; save() }

    /// A copy, to make a variant ("Title + boom copy").
    func duplicate(_ id: UUID) {
        guard let i = combos.firstIndex(where: { $0.id == id }) else { return }
        var copy = Combo(name: combos[i].name + " copy", fragment: combos[i].fragment)
        copy.useCount = 0
        combos.insert(copy, at: i + 1)
        save()
    }

    /// Moves a combo to the top of the list, so it gets ⌃1.
    func moveToTop(_ id: UUID) {
        guard let i = combos.firstIndex(where: { $0.id == id }) else { return }
        combos.insert(combos.remove(at: i), at: 0)
        save()
    }

    /// A name not used yet: "Combo 3".
    var suggestedName: String {
        var n = combos.count + 1
        while combos.contains(where: { $0.name == "Combo \(n)" }) { n += 1 }
        return "Combo \(n)"
    }
}

/// Saving and inserting combos (FLOW-001).
extension EditorSession {
    /// ⌘⇧S: asks for a name (the window shows a prompt while this is set).
    func askToSaveCombo() {
        guard canCopyItems else { NSSound.beep(); return }
        comboPrompt = .save(name: ComboStore.shared.suggestedName)
    }

    /// Saves the selected items as a new combo.
    func saveSelectionAsCombo(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard let fragment = selectedFragment() else {
            lastError = "Select the items to save (captions can't be part of a combo)."
            return
        }
        ComboStore.shared.add(Combo(name: name, fragment: fragment))
        // The saved items now count as an insert of the combo.
        groupSelectedItems(asCombo: name)
    }

    /// Changes what a combo contains to the selected items (to change a style or sound once,
    /// for every future insert).
    func replaceCombo(_ id: UUID) {
        guard let fragment = selectedFragment() else {
            lastError = "Select the items the combo should contain."
            return
        }
        ComboStore.shared.update(id) { $0.fragment = fragment }
    }

    /// Marks the selected items as one insert of a combo, so selecting one highlights the rest.
    private func groupSelectedItems(asCombo name: String) {
        let group = GroupID()
        let ops = selectedItemIDs.compactMap { id -> EditOperation? in
            guard var item = video.item(id)?.item else { return nil }
            item.groupID = group
            item.comboName = name
            return .updateItem(videoID, item)
        }
        guard !ops.isEmpty else { return }
        perform(ops, label: "Save as combo \"\(name)\"")
    }

    /// Inserts a combo at the playhead or, when words or a stretch of the timeline are
    /// selected, fitted to them (titles and images stretch to cover the selection). The title
    /// in it is then selected, so its text can be typed straight away.
    func insertCombo(_ id: UUID) {
        guard let combo = ComboStore.shared.combo(id) else { return }
        let range = selectedTimeRange
        let ids = insertFragment(combo.fragment, at: range?.start ?? playhead, fitting: range,
                                 comboName: combo.name, label: "Insert combo \"\(combo.name)\"")
        guard !ids.isEmpty else { return }
        ComboStore.shared.update(id) { $0.lastUsed = Date(); $0.useCount += 1 }
        if let title = ids.first(where: { if case .title = video.item($0)?.item.content { true } else { false } }) {
            selection = .item(title)
        }
        if let start = ids.compactMap({ resolved.itemTimes[$0]?.start }).min() { seek(to: start) }
    }

    /// The items inserted together with this one (same combo insert), this one included.
    func comboParts(of item: Item) -> Set<ItemID> {
        guard let group = item.groupID else { return [item.id] }
        return Set(video.layers.flatMap(\.items).filter { $0.groupID == group }.map(\.id))
    }

    /// Selects every part of the combo insert this item belongs to.
    func selectComboParts(of item: Item) { select(items: comboParts(of: item)) }

    /// Edit combo ▸ Update: the combo this item came from now contains its parts as they are
    /// here (e.g. after changing the title's style or swapping the sound).
    func updateCombo(from item: Item) {
        guard let name = item.comboName, let combo = ComboStore.shared.combos.first(where: { $0.name == name }) else { return }
        selectComboParts(of: item)
        replaceCombo(combo.id)
        notice = ("Combo updated", "Future inserts of \"\(name)\" use these parts.")
    }

    /// ⌃1…⌃9.
    func insertCombo(number n: Int) {
        let combos = ComboStore.shared.combos
        guard n >= 1, n <= combos.count else { NSSound.beep(); return }
        insertCombo(combos[n - 1].id)
    }
}

/// The name prompt shown for Save as Combo and Rename.
enum ComboPrompt: Equatable {
    case save(name: String)
    case rename(UUID, name: String)
}
