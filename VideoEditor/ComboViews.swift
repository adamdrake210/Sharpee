import SwiftUI
import EditorCore

/// The combo palette (`;`): type to search, ↑/↓ to choose, Return to insert (FLOW-001). The
/// most recently used combos come first. Inserting fits the combo to the selected words, if
/// any, or puts it at the playhead.
struct ComboPalette: View {
    let session: EditorSession
    @State private var query = ""
    @State private var chosen = 0
    @FocusState private var searchFocused: Bool
    private let store = ComboStore.shared

    var body: some View {
        let results = Combo.search(store.combos, for: query)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.3.layers.3d").foregroundStyle(Color(Theme.secondaryLabel))
                TextField("Insert combo…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit { insert(results) }
                    .onChange(of: query) { chosen = 0 }
                    .onKeyPress(.downArrow) { chosen = min(chosen + 1, max(0, results.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { chosen = max(chosen - 1, 0); return .handled }
                    .onKeyPress(.escape) { session.comboPaletteShown = false; return .handled }
            }
            .padding(12)
            Divider()
            if results.isEmpty {
                Text(store.combos.isEmpty
                     ? "No combos yet. Select items on the timeline (⇧-click for several) and choose Save as Combo (⌘⇧S)."
                     : "No combo matches \"\(query)\".")
                    .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, combo in
                                row(combo, chosen: i == chosen)
                                    .id(combo.id)
                                    .onTapGesture { chosen = i; insert(results) }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: chosen) { if results.indices.contains(chosen) { scroll.scrollTo(results[chosen].id) } }
                }
                .frame(maxHeight: 320)
            }
            Divider()
            Text(session.selectedTimeRange == nil ? "Inserts at the playhead" : "Fits to the selected words")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 420)
        .onAppear { searchFocused = true }
    }

    private func row(_ combo: Combo, chosen: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(combo.name).font(.system(size: 13))
                Text(combo.summary).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
            Spacer()
            if let n = store.hotkey(for: combo.id) {
                Text("⌃\(n)").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(chosen ? Color(Theme.accent).opacity(0.35) : .clear))
        .contentShape(Rectangle())
    }

    private func insert(_ results: [Combo]) {
        guard results.indices.contains(chosen) else { return }
        session.comboPaletteShown = false
        session.insertCombo(results[chosen].id)
    }
}

/// A combo in the library sidebar: name, what's in it, its ⌃ hotkey. Double-click (or the
/// menu) inserts it; right-click to rename, duplicate, update or delete it.
struct ComboRow: View {
    let session: EditorSession
    let combo: Combo
    private let store = ComboStore.shared

    var body: some View {
        let highlighted = session.selectedItem?.item.comboName == combo.name
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(combo.name).lineLimit(1)
                Text(combo.summary).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
            Spacer()
            if let n = store.hotkey(for: combo.id) {
                Text("⌃\(n)").foregroundStyle(Color(Theme.secondaryLabel)).font(.system(size: 11))
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? Color(Theme.fieldFill) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { session.insertCombo(combo.id) }
        .help("Double-click to insert at the playhead (or over the selected words)")
        .contextMenu {
            Button("Insert") { session.insertCombo(combo.id) }
            Divider()
            Button("Rename…") { session.comboPrompt = .rename(combo.id, name: combo.name) }
            Button("Duplicate") { store.duplicate(combo.id) }
            Button("Replace with Selected Items") { session.replaceCombo(combo.id) }
                .disabled(!session.canCopyItems)
            Button("Move to Top (⌃1)") { store.moveToTop(combo.id) }
            Divider()
            Button("Delete") { store.delete(combo.id) }
        }
    }
}

extension View {
    /// The name prompt for Save as Combo and Rename (FLOW-001).
    func comboPrompt(_ session: EditorSession) -> some View {
        modifier(ComboPromptModifier(session: session))
    }
}

private struct ComboPromptModifier: ViewModifier {
    @Bindable var session: EditorSession
    @State private var name = ""

    func body(content: Content) -> some View {
        let renaming: Bool = { if case .rename = session.comboPrompt { true } else { false } }()
        content
            .alert(renaming ? "Rename Combo" : "Save as Combo",
                   isPresented: Binding(get: { session.comboPrompt != nil }, set: { if !$0 { session.comboPrompt = nil } })) {
                TextField("Name", text: $name)
                Button(renaming ? "Rename" : "Save") { finish() }
                Button("Cancel", role: .cancel) { session.comboPrompt = nil }
            } message: {
                Text(renaming ? "" : "The selected items are saved in the library, for every project. Insert them with ; or ⌃1…⌃9.")
            }
            .onChange(of: session.comboPrompt) {
                switch session.comboPrompt {
                case .save(let n), .rename(_, let n): name = n
                case nil: break
                }
            }
            .sheet(isPresented: $session.comboPaletteShown) { ComboPalette(session: session) }
    }

    private func finish() {
        let prompt = session.comboPrompt
        session.comboPrompt = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        switch prompt {
        case .save: session.saveSelectionAsCombo(named: trimmed)
        case .rename(let id, _): ComboStore.shared.update(id) { $0.name = trimmed }
        case nil: break
        }
    }
}
