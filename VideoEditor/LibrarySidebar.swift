import SwiftUI
import EditorCore

/// The library source list on the left (handoff §3.1).
///
/// "This project" shows the project's media and takes; "Library · all projects" shows the
/// shared media library (videos, images, sounds: `MediaLibrary`, a folder on disk) and the
/// other shared things (combos, styles, templates, layouts), which are still sample data.
/// Library media can be dragged onto the timeline.
struct LibrarySidebar: View {
    let session: EditorSession
    @State private var search = ""
    @State private var mediaExpanded = true
    @State private var takesExpanded = false
    @State private var combosExpanded = false
    @State private var expandedKinds: Set<MediaLibrary.Kind> = [.video, .image]
    @State private var dropTargeted = false
    private let library = MediaLibrary.shared

    /// Sample library contents until the real library lands (LIB-001…009).
    private let combos = [("Title + quiet boom", "⌃1"), ("Lower third + whoosh", "⌃2"),
                          ("Zoom 111 + pop", "⌃3"), ("Chapter card", "⌃4")]
    private let otherSections: [(name: String, symbol: String, count: Int)] = [
        ("Caption & title styles", "textformat", 8), ("Text animations", "character", 15),
        ("Layouts", "rectangle.split.2x1", 4),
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
                Section {
                    ForEach(MediaLibrary.Kind.allCases, id: \.self) { kind in
                        let entries = library.entries.filter { $0.kind == kind && matches($0.name) }
                        DisclosureGroup(isExpanded: Binding(get: { expandedKinds.contains(kind) },
                                                            set: { if $0 { expandedKinds.insert(kind) } else { expandedKinds.remove(kind) } })) {
                            if entries.isEmpty {
                                Text(search.isEmpty ? "Drop files here, or click +" : "No matches")
                                    .foregroundStyle(.secondary).font(.system(size: 12))
                            }
                            ForEach(entries) { entry in
                                LibraryMediaRow(entry: entry, library: library)
                            }
                        } label: {
                            LibrarySectionRow(name: kind.title, symbol: kind.symbol,
                                              count: library.entries.filter { $0.kind == kind }.count)
                        }
                    }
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
                } header: {
                    HStack {
                        Text("Library · all projects")
                        Spacer()
                        Button { addFiles() } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("Add files to the library (they're copied into the library folder)")
                        Button { NSWorkspace.shared.open(MediaLibrary.folder) } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless)
                            .help("Show the library folder in Finder")
                    }
                }
            }
            .listStyle(.sidebar)
            // Files dragged in from Finder are copied into the library.
            .dropDestination(for: URL.self) { urls, _ in
                let outside = urls.filter { !$0.path.hasPrefix(MediaLibrary.folder.path) }
                guard !outside.isEmpty else { return false }
                do { try library.add(outside) } catch { session.lastError = error.localizedDescription }
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 8).stroke(Color(Theme.accent), lineWidth: 2).padding(4)
                        .allowsHitTesting(false)
                }
            }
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

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add to Library"
        panel.prompt = "Add"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .image, .audio]
        guard panel.runModal() == .OK else { return }
        do { try library.add(panel.urls) } catch { session.lastError = error.localizedDescription }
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
                .overlay(Image(systemName: source.kind == .screen ? "rectangle.on.rectangle"
                               : source.kind == .image ? "photo" : MediaLibrary.contains(source.location.path) ? "film" : "person.fill")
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
        if source.kind == .image { return "Image · \(source.pixelWidth)×\(source.pixelHeight)" }
        if source.kind == .audio { return "Sound" }
        let res = source.kind == .screen ? "Screen"
            : max(source.pixelWidth, source.pixelHeight) > 1920 ? "4K" : "\(min(source.pixelWidth, source.pixelHeight))p"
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

/// A file in the shared library: thumbnail, name, length or size. Drag it onto the timeline.
struct LibraryMediaRow: View {
    let entry: MediaLibrary.Entry
    let library: MediaLibrary

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let image = library.thumbnails[entry.url] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(Color(Theme.clipBackground))
                        .overlay(Image(systemName: entry.kind.symbol).font(.system(size: 11))
                            .foregroundStyle(Color(Theme.secondaryLabel)))
                }
            }
            .frame(width: 48, height: 27)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(Theme.separator), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                if entry.isEmpty {
                    Label("Empty file (0 bytes)", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                } else {
                    Text(library.details[entry.url] ?? " ").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
        }
        .frame(height: 40)
        .help(entry.isEmpty
              ? "This file is empty: its copy or download never finished. Move it to the Trash and add the original again."
              : "Drag onto the timeline: onto a scene or between scenes to make it a scene, above the scenes to put it on a layer.")
        // Dragged as a file URL, which the timeline (an AppKit view) accepts.
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Button("Move to Trash") { try? library.moveToTrash(entry) }
        }
    }
}
