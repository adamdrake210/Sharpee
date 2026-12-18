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
    @State private var expandedKinds: Set<MediaLibrary.Kind> = [.video, .image]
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
                        ForEach(session.project.sources.filter { $0.kind != .audio && !$0.isBlank && matches($0.name) }) { source in
                            MediaItemRow(session: session, source: source)
                        }
                    } label: {
                        LibrarySectionRow(name: "Media", symbol: "folder", count: session.project.sources.filter { !$0.isBlank }.count)
                    }
                    MarkersSection(session: session)
                    // Everything recorded in this project, even takes that were undone (REC-002).
                    let takes = session.takes
                    DisclosureGroup(isExpanded: $takesExpanded) {
                        if takes.isEmpty {
                            Text("Nothing recorded yet (⌘⇧R)").foregroundStyle(.secondary).font(.system(size: 12))
                        }
                        ForEach(takes.filter { matches($0.title) }) { take in
                            TakeRow(session: session, take: take)
                        }
                    } label: {
                        LibrarySectionRow(name: "Takes", symbol: "record.circle", count: takes.count)
                    }
                }
                Section {
                    ForEach(MediaLibrary.Kind.allCases, id: \.self) { kind in
                        let entries = library.entries.filter { $0.kind == kind && matches($0.name) }
                        DisclosureGroup(isExpanded: Binding(get: { expandedKinds.contains(kind) },
                                                            set: { if $0 { expandedKinds.insert(kind) } else { expandedKinds.remove(kind) } })) {
                            if kind == .audio {
                                if entries.isEmpty {
                                    Text(search.isEmpty ? "Drop files here, or click +" : "No matches")
                                        .foregroundStyle(.secondary).font(.system(size: 12))
                                }
                                ForEach(entries) { entry in
                                    LibraryMediaRow(session: session, entry: entry, library: library)
                                }
                            } else {
                                // Videos and images: a grid of the newest, with its own search.
                                LibraryMediaGrid(session: session, kind: kind, library: library, sidebarSearch: search)
                            }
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
                        ForEach(comboStore.combos.filter { matches($0.name) }) { combo in
                            ComboRow(session: session, combo: combo)
                        }
                    } label: {
                        LibrarySectionRow(name: "Combos", symbol: "square.3.layers.3d", count: comboStore.combos.count)
                    }
                    // Title styles (QUICK-005): click one to use it on the selected title, or to
                    // add a title in it. The star is the default for new titles.
                    DisclosureGroup(isExpanded: $titleStylesExpanded) {
                        let _ = session.libraryVersion
                        ForEach(TitleLibrary.all.filter { matches($0.name) }, id: \.name) { style in
                            TitleStyleRow(session: session, style: style)
                        }
                    } label: {
                        LibrarySectionRow(name: "Title styles", symbol: "textformat", count: TitleLibrary.all.count)
                    }
                    // Caption styles (CAP-004, LIB-009): click one to use it on the selected
                    // captions, or to caption the selected words in it.
                    DisclosureGroup(isExpanded: $captionStylesExpanded) {
                        let _ = session.libraryVersion
                        ForEach(CaptionLibrary.all.filter { matches($0.name) }, id: \.name) { style in
                            CaptionStyleRow(session: session, style: style)
                        }
                    } label: {
                        LibrarySectionRow(name: "Caption styles", symbol: "captions.bubble", count: CaptionLibrary.all.count)
                    }
                    // Text animations (CAP-008, LIB-009): how titles come in and go out.
                    DisclosureGroup(isExpanded: $animationsExpanded) {
                        let _ = session.libraryVersion
                        ForEach(TextAnimationLibrary.all.filter { matches($0.name) }, id: \.name) { template in
                            TextAnimationRow(session: session, template: template)
                        }
                    } label: {
                        LibrarySectionRow(name: "Text animations", symbol: "wand.and.sparkles", count: TextAnimationLibrary.all.count)
                    }
                    // Camera layouts (REC-006): how the camera shows over a screen recording.
                    DisclosureGroup(isExpanded: $layoutsExpanded) {
                        let _ = session.libraryVersion
                        ForEach(CameraLayoutLibrary.all.filter { matches($0.name) }, id: \.name) { layout in
                            CameraLayoutRow(session: session, layout: layout)
                        }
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

/// A media file: thumbnail, name and a status line ("4K · preview 62%").
struct MediaItemRow: View {
    let session: EditorSession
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
        .help("\(source.name). Drag onto the timeline (onto the scenes for a new scene, above them for a layer), or right-click ▸ Add to Timeline.")
        // Dragged as a file URL, like library files; the timeline finds it's already in the project.
        .onDrag { NSItemProvider(object: (MediaFiles.url(for: source, package: session.packageURL) ?? URL(fileURLWithPath: "/")) as NSURL) }
        .contextMenu {
            Menu("Add to Timeline") {
                Button("As a New Scene at the Playhead") { session.addToTimeline(source, asScene: true) }
                    .disabled(source.kind == .audio)
                Button("On a Layer at the Playhead") { session.addToTimeline(source, asScene: false) }
            }
            if let url = MediaFiles.url(for: source, package: session.packageURL) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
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


/// A sound in the shared library: icon, name, length. Drag it onto the timeline. (Videos and
/// images are a grid: `LibraryMediaGrid`.)
struct LibraryMediaRow: View {
    let session: EditorSession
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
            InsertIntoTimelineMenu(session: session, entry: entry)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Button("Move to Trash") { try? library.moveToTrash(entry) }
        }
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


/// A title style in the library: a preview, its name, and a star if it's the default. Click to
/// use it on the selected title (or add a title in it); right-click to make it the default or
/// delete a saved one.
struct TitleStyleRow: View {
    let session: EditorSession
    let style: TitleStyle

    /// The selected item, if it's a title.
    private var selectedTitle: Item? {
        guard case .item(let id) = session.selection, let item = session.video.item(id)?.item,
              item.titleLook != nil else { return nil }
        return item
    }

    var body: some View {
        let _ = session.libraryVersion          // redraw when the default or saved styles change
        let isDefault = TitleLibrary.isDefault(style.name)
        HStack(spacing: 8) {
            TitleStyleThumbnail(style: style, selected: false).frame(width: 56)
            Text(style.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 0)
            if isDefault {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow).help("New titles get this style")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { use() }
        .help(selectedTitle == nil ? "Add a title in this style at the playhead" : "Use this style on the selected title")
        .contextMenu {
            Button("Add Title in This Style") { session.addTitle(style: style) }.disabled(!session.canAddTitle)
            if let title = selectedTitle {
                Button("Use on Selected Title") { apply(to: title) }
            }
            Divider()
            Button("Make Default") { TitleLibrary.setDefault(style.name); session.libraryVersion += 1 }.disabled(isDefault)
            if TitleLibrary.isSaved(style.name) {
                Button(TitleStyle.builtIn(named: style.name) != nil ? "Restore Built-in Style" : "Delete Style", role: .destructive) {
                    TitleLibrary.delete(style.name); session.libraryVersion += 1
                }
            }
        }
    }

    private func use() {
        if let title = selectedTitle { apply(to: title) } else if session.canAddTitle { session.addTitle(style: style) }
    }

    private func apply(to title: Item) {
        var changed = title
        changed.setTitleLook(style)
        session.updateItem(changed, label: "Title style")
    }
}


/// A caption style in the library: a small "Aa" in its look, its name, and a star if new
/// captions get it. Click to use it on the selected captions, or to caption the selected words.
struct CaptionStyleRow: View {
    let session: EditorSession
    let style: CaptionStyle

    var body: some View {
        let _ = session.libraryVersion          // redraw when the default or saved styles change
        let short = session.video.kind == .short
        let isDefault = CaptionLibrary.isDefault(style.name, translated: false, short: short)
        HStack(spacing: 8) {
            CaptionStyleSwatch(style: style).frame(width: 56)
            Text(style.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 0)
            if isDefault {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow).help("New captions get this style")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if session.canUseCaptionStyle { session.useCaptionStyle(style) } }
        .help(session.selectedCaptions.isEmpty ? "Select words, then click to caption them in this style"
                                               : "Use this style on the selected captions")
        .contextMenu {
            if session.selectedCaptions.isEmpty {
                Button("Add Captions to Selection in This Style") { session.useCaptionStyle(style) }
                    .disabled(!session.canAddCaptions)
            } else {
                Button("Use on Selected Captions") { session.useCaptionStyle(style) }
            }
            Divider()
            Button(short ? "Make Default for Shorts" : "Make Default") {
                CaptionLibrary.setDefault(style.name, translated: false, short: short); session.libraryVersion += 1
            }
            .disabled(isDefault)
            Button(short ? "Make Default for Shorts' Subtitles" : "Make Default for Subtitles") {
                CaptionLibrary.setDefault(style.name, translated: true, short: short); session.libraryVersion += 1
            }
            .disabled(CaptionLibrary.isDefault(style.name, translated: true, short: short))
            if CaptionLibrary.isSaved(style.name) {
                Button(CaptionStyle.builtIn.contains { $0.name == style.name } ? "Restore Built-in Style" : "Delete Style",
                       role: .destructive) {
                    CaptionLibrary.delete(style.name); session.libraryVersion += 1
                }
            }
        }
    }
}

/// "Aa" in a caption style's font, colour and box, on a dark tile.
struct CaptionStyleSwatch: View {
    let style: CaptionStyle

    var body: some View {
        // Core Text's weight scale (0 regular … 0.62 black) to SwiftUI's named weights.
        let weight: Font.Weight = style.weight >= 0.5 ? .heavy : style.weight >= 0.35 ? .bold
            : style.weight >= 0.2 ? .semibold : .regular
        let font = style.font.map { Font.custom($0, size: 13).weight(weight) } ?? .system(size: 13, weight: weight)
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(white: 0.35))
            .overlay {
                Text(style.uppercase ? "AA" : "Aa")
                    .font(font)
                    .foregroundStyle(Color(nsColor: NSColor(hex: style.color)))
                    .padding(.horizontal, 4)
                    .background(style.boxColor.map { Color(nsColor: NSColor(hex: $0)).opacity(style.boxOpacity) } ?? .clear)
                    .shadow(color: style.shadow ? .black.opacity(0.6) : .clear, radius: 1, y: 1)
            }
            .frame(height: 28)
    }
}

/// A text animation template: its name, what it does ("Pop in · Fade out"), and a star if new
/// titles get it. Click to use it on the selected titles (and for new titles).
struct TextAnimationRow: View {
    let session: EditorSession
    let template: TextAnimationTemplate

    var body: some View {
        let _ = session.libraryVersion
        let isDefault = TextAnimationLibrary.isDefault(template)
        HStack(spacing: 8) {
            Image(systemName: "wand.and.sparkles").font(.system(size: 11))
                .foregroundStyle(Color(Theme.secondaryLabel)).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(template.name).font(.system(size: 12)).lineLimit(1)
                Text(template.summary).font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isDefault {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow).help("New titles get this animation")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { session.useAnimation(template) }
        .help(session.selectedTitles.isEmpty ? "Click: new titles get this animation"
                                             : "Use this animation on the selected titles (new titles get it too)")
        .contextMenu {
            Button("Use on Selected Titles") { session.useAnimation(template) }.disabled(session.selectedTitles.isEmpty)
            Button("Use for New Titles") {
                EditorSession.lastTitleAnimation = (template.animateIn, template.animateOut); session.libraryVersion += 1
            }
            .disabled(isDefault)
            if TextAnimationLibrary.isSaved(template.name) {
                Divider()
                Button(TextAnimationTemplate.builtIn(named: template.name) != nil ? "Restore Built-in Animation" : "Delete Animation",
                       role: .destructive) {
                    TextAnimationLibrary.delete(template.name); session.libraryVersion += 1
                }
            }
        }
    }
}


/// A take in "This project ▸ Takes": what was recorded, how long, when, and whether it's used.
/// Click to jump to it; right-click to put it into the video again (e.g. after an undo).
struct TakeRow: View {
    let session: EditorSession
    let take: Take
    @State private var length: String?
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let used = session.videos(using: take)
        let here = used.contains { $0.id == session.videoID }
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel)).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(take.title).font(.system(size: 12.5)).lineLimit(1)
                Text([take.mode.name, length, take.date.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }
                        .joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !here {
                Text(used.isEmpty ? "Not used" : "In \(used.map(\.name).joined(separator: ", "))")
                    .font(.system(size: 10.5)).lineLimit(1)
                    .foregroundStyle(used.isEmpty ? Color.orange : Color(Theme.secondaryLabel))
            }
        }
        .frame(height: 38)
        .contentShape(Rectangle())
        .onTapGesture { if let t = session.firstTime(of: take) { session.seek(to: t) } }
        .help(here ? "Click to go to it in the video" : "Not in this video: right-click ▸ Add to Timeline to put it back")
        .onDrag { NSItemProvider(object: (take.files.first ?? URL(fileURLWithPath: "/")) as NSURL) }
        .task(id: take.files.first) {
            guard let file = take.files.first, let seconds = try? await AVURLAsset(url: file).load(.duration).seconds,
                  seconds.isFinite else { return }
            length = MediaLibrary.duration(seconds)
        }
        .contextMenu {
            if take.mode == .voice {
                Button("Add as Voiceover at the Playhead") { session.placeTakeAgain(take, asScene: false) }
            } else {
                Menu("Add to Timeline") {
                    Button("As a New Scene at the Playhead") { session.placeTakeAgain(take, asScene: true) }
                    Button("On a Layer at the Playhead") { session.placeTakeAgain(take, asScene: false) }
                }
            }
            Button("Rename…") { newName = take.title; renaming = true }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(take.files) }
        }
        .alert("Rename Take", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { session.renameTake(take, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its recordings in this project take the new name too. The files keep theirs.")
        }
    }

    private var symbol: String {
        switch take.mode {
        case .camera: "person.crop.rectangle"
        case .screenAndCamera: "rectangle.inset.bottomright.filled"
        case .phoneAndCamera: "iphone"
        case .screenOnly: "display"
        case .voice: "mic"
        }
    }
}
