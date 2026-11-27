import SwiftUI
import EditorCore

/// The library source list on the left (handoff §3.1).
///
/// "This project" shows the project's media and takes; "Library · all projects" shows the
/// shared library (combos, styles, templates, layouts, sounds). The shared library doesn't
/// exist in EditorCore yet, so its contents are sample data matching the mockup.
struct LibrarySidebar: View {
    let session: EditorSession
    @State private var search = ""
    @State private var mediaExpanded = true
    @State private var takesExpanded = false
    @State private var combosExpanded = true

    /// Sample library contents until the real library lands (LIB-001…009).
    private let combos = [("Title + quiet boom", "⌃1"), ("Lower third + whoosh", "⌃2"),
                          ("Zoom 111 + pop", "⌃3"), ("Chapter card", "⌃4")]
    private let otherSections: [(name: String, symbol: String, count: Int)] = [
        ("Caption & title styles", "textformat", 8), ("Text animations", "character", 15),
        ("Layouts", "rectangle.split.2x1", 4), ("Sounds & music", "music.note", 23),
    ]

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 4)
            List {
                Section("This project") {
                    DisclosureGroup(isExpanded: $mediaExpanded) {
                        ForEach(session.project.sources.filter { $0.kind != .audio && !$0.isBlank && matches($0.name) }) { source in
                            MediaItemRow(source: source)
                        }
                    } label: {
                        LibrarySectionRow(name: "Media", symbol: "folder", count: session.project.sources.filter { !$0.isBlank }.count)
                    }
                    DisclosureGroup(isExpanded: $takesExpanded) {
                        Text("No takes yet").foregroundStyle(.secondary).font(.system(size: 12))
                    } label: {
                        LibrarySectionRow(name: "Takes", symbol: "record.circle", count: 0)
                    }
                }
                Section("Library · all projects") {
                    DisclosureGroup(isExpanded: $combosExpanded) {
                        ForEach(combos.filter { matches($0.0) }, id: \.0) { combo in
                            ComboRow(name: combo.0, hotkey: combo.1,
                                     highlighted: session.selectedItem?.item.comboName == combo.0)
                        }
                    } label: {
                        LibrarySectionRow(name: "Combos", symbol: "square.3.layers.3d", count: 12)
                    }
                    ForEach(otherSections, id: \.name) { section in
                        DisclosureGroup {
                            Text("Coming with the library").foregroundStyle(.secondary).font(.system(size: 12))
                        } label: {
                            LibrarySectionRow(name: section.name, symbol: section.symbol, count: section.count)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(Theme.secondaryLabel))
            TextField("Search library", text: $search).textFieldStyle(.plain)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.fieldFill)))
    }

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedCaseInsensitiveContains(search)
    }
}

/// A section row: accent icon, label and a count.
struct LibrarySectionRow: View {
    let name: String
    let symbol: String
    let count: Int
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color(Theme.accent)).frame(width: 16)
            Text(name)
            Spacer()
            Text("\(count)").foregroundStyle(Color(Theme.secondaryLabel)).monospacedDigit()
        }
        .frame(height: 28)
    }
}

/// A media file: thumbnail, name and a status line ("4K · preview 62%").
struct MediaItemRow: View {
    let source: SourceMedia

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(source.kind == .screen ? Color(Theme.controlBackground) : Color(Theme.clipBackground))
                .overlay(Image(systemName: source.kind == .screen ? "rectangle.on.rectangle" : "person.fill")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(Theme.separator), lineWidth: 0.5))
                .frame(width: 48, height: 27)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(status).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    if case .building(let p) = source.proxy {
                        ProgressView(value: p).progressViewStyle(.linear).frame(width: 46).controlSize(.mini)
                    }
                }
            }
        }
        .frame(height: 44)
        .help(source.name)
    }

    private var status: String {
        let res = source.kind == .screen ? "Screen" : (max(source.pixelWidth, source.pixelHeight) > 1920 ? "4K" : "1080p")
        if source.kind == .screen { return "\(res) · speech-locked" }
        switch source.proxy {
        case .notNeeded: return res
        case .building(let p): return "\(res) · preview \(Int(p * 100))%"
        case .ready: return "\(res) · preview ready"
        }
    }
}

/// A combo: name with its hotkey on the right. Highlighted when it made the current selection.
struct ComboRow: View {
    let name: String
    let hotkey: String
    let highlighted: Bool
    var body: some View {
        HStack {
            Text(name)
            Spacer()
            Text(hotkey).foregroundStyle(Color(Theme.secondaryLabel)).font(.system(size: 11))
        }
        .frame(height: 26)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? Color(Theme.fieldFill) : .clear))
    }
}
