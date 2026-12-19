import SwiftUI
import AVFoundation
import EditorCore

/// The library source list on the left (handoff §3.1).
///
/// "This project" shows the project's media and takes; "Library · all projects" shows the
/// shared media library (videos, images, sounds: `MediaLibrary`, a folder on disk) and the
/// other shared things: combos (`ComboStore`), and styles, templates and layouts, which are
/// still sample data.
/// Library media can be dragged onto the timeline.
struct LibrarySidebar: View {
    let session: EditorSession
    @State private var search = ""
    @State private var videosExpanded = true
    @State private var mediaExpanded = true
    @State private var takesExpanded = true
    @State private var combosExpanded = true
    @State private var titleStylesExpanded = true
    @State private var captionStylesExpanded = true
    @State private var animationsExpanded = false
    @State private var layoutsExpanded = true
    @State private var expandedKinds: Set<MediaLibrary.Kind> = [.video, .image, .audio]
    @State private var dropTargeted = false
    private let library = MediaLibrary.shared

    private let comboStore = ComboStore.shared

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 4)
            List {
                Section("This project") {
                    // The project's videos (the long-form and its Shorts): click one to open it.
                    DisclosureGroup(isExpanded: $videosExpanded) {
                        ForEach(session.videos) { video in
                            VideoRow(session: session, video: video)
                        }
                        Button { session.shortBriefShown = true } label: {
                            Label("New Short with AI…", systemImage: "sparkles").font(.system(size: 12))
                        }
                        .buttonStyle(.borderless)
                    } label: {
                        LibrarySectionRow(name: "Videos", symbol: "film", count: session.videos.count)
                    }
                    DisclosureGroup(isExpanded: $mediaExpanded) {
                        // A grid of thumbnails, like the library's videos.
                        ProjectMediaGrid(session: session, sidebarSearch: search)
                    } label: {
                        LibrarySectionRow(name: "Media", symbol: "folder", count: ProjectMediaGrid.shownSources(session.project.sources).count)
                    }
                    MarkersSection(session: session)
                    // Everything recorded in this project, even takes that were undone (REC-002).
                    let takes = session.takes
                    DisclosureGroup(isExpanded: $takesExpanded) {
                        TakesGrid(session: session, takes: takes, sidebarSearch: search)
                    } label: {
                        LibrarySectionRow(name: "Takes", symbol: "record.circle", count: takes.count)
                    }
                }
                Section {
                    ForEach(MediaLibrary.Kind.allCases, id: \.self) { kind in
                        DisclosureGroup(isExpanded: Binding(get: { expandedKinds.contains(kind) },
                                                            set: { if $0 { expandedKinds.insert(kind) } else { expandedKinds.remove(kind) } })) {
                            // A grid of the newest, with its own search.
                            LibraryMediaGrid(session: session, kind: kind, library: library, sidebarSearch: search)
                        } label: {
                            LibrarySectionRow(name: kind.title, symbol: kind.symbol,
                                              count: library.entries.filter { $0.kind == kind }.count)
                        }
                    }
                    // Combos (FLOW-001): saved groups of items, for every project.
                    DisclosureGroup(isExpanded: $combosExpanded) {
                        if comboStore.combos.isEmpty {
                            Text("Select items, then Save as Combo (⌘⇧S)")
                                .foregroundStyle(.secondary).font(.system(size: 12))
                        }
                        CombosGrid(session: session, combos: comboStore.combos.filter { matches($0.name) })
                    } label: {
                        LibrarySectionRow(name: "Combos", symbol: "square.3.layers.3d", count: comboStore.combos.count)
                    }
                    // Title styles (QUICK-005): click one to use it on the selected title, or to
                    // add a title in it. The star is the default for new titles.
                    DisclosureGroup(isExpanded: $titleStylesExpanded) {
                        let _ = session.libraryVersion
                        TitleStylesGrid(session: session, styles: TitleLibrary.all.filter { matches($0.name) })
                    } label: {
                        LibrarySectionRow(name: "Title styles", symbol: "textformat", count: TitleLibrary.all.count)
                    }
                    // Caption styles (CAP-004, LIB-009): click one to use it on the selected
                    // captions, or to caption the selected words in it.
                    DisclosureGroup(isExpanded: $captionStylesExpanded) {
                        let _ = session.libraryVersion
                        CaptionStylesGrid(session: session, styles: CaptionLibrary.all.filter { matches($0.name) })
                    } label: {
                        LibrarySectionRow(name: "Caption styles", symbol: "captions.bubble", count: CaptionLibrary.all.count)
                    }
                    // Text animations (CAP-008, LIB-009): how titles come in and go out.
                    DisclosureGroup(isExpanded: $animationsExpanded) {
                        let _ = session.libraryVersion
                        TextAnimationsGrid(session: session, templates: TextAnimationLibrary.all.filter { matches($0.name) })
                    } label: {
                        LibrarySectionRow(name: "Text animations", symbol: "wand.and.sparkles", count: TextAnimationLibrary.all.count)
                    }
                    // Camera layouts (REC-006): how the camera shows over a screen recording.
                    DisclosureGroup(isExpanded: $layoutsExpanded) {
                        let _ = session.libraryVersion
                        CameraLayoutsGrid(session: session, layouts: CameraLayoutLibrary.all.filter { matches($0.name) })
                    } label: {
                        LibrarySectionRow(name: "Layouts", symbol: "rectangle.inset.bottomright.filled", count: CameraLayoutLibrary.all.count)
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

/// A video of the project in the sidebar: landscape or portrait icon, name, length. Click to open
/// it; the open one is highlighted.
struct VideoRow: View {
    let session: EditorSession
    let video: Video

    var body: some View {
        let open = video.id == session.videoID
        HStack(spacing: 8) {
            Image(systemName: video.kind == .short ? "rectangle.portrait" : "rectangle")
                .foregroundStyle(open ? Color(Theme.accent) : Color(Theme.secondaryLabel))
                .frame(width: 18)
            Text(video.name).lineLimit(1).fontWeight(open ? .semibold : .regular)
            Spacer()
            Text(Timecode.string(session.duration(of: video), decimals: 0))
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color(Theme.secondaryLabel))
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { session.switchVideo(video.id) }
        .help(open ? "Open now" : "Open \(video.name)")
        .contextMenu {
            Button("Open") { session.switchVideo(video.id) }
            Button("Rename…") { session.switchVideo(video.id); session.renamingVideo = true }
            Button("Delete…") { session.switchVideo(video.id); session.deletingVideo = true }
                .disabled(session.videos.count < 2)
        }
    }
}
