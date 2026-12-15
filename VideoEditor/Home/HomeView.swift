import SwiftUI
import UniformTypeIdentifiers
import EditorCore

/// The home screen: every project, as a grid of thumbnails or a sortable list, with search,
/// New Project and Open Other…. Click a project to open it. Right-click for Show in Finder,
/// Rename, Duplicate and Move to Trash. Reached with the house button in the editor's toolbar
/// (or File ▸ Projects, ⇧⌘H).
struct HomeView: View {
    @Environment(AppState.self) private var app
    @State private var index = ProjectIndex()
    @State private var search = ""
    @AppStorage("HomeViewMode", store: .app) private var mode = "grid"
    @AppStorage("HomeSort", store: .app) private var sort = "recent"
    @State private var listOrder: [KeyPathComparator<ProjectSummary>] = [KeyPathComparator(\.sortModified, order: .reverse)]
    @State private var listSelection: ProjectSummary.ID?
    @State private var renaming: ProjectSummary?
    @State private var newName = ""
    @State private var trashing: ProjectSummary?
    @State private var dropTargeted = false

    /// The projects to show: matching the search, in the chosen order.
    private var shown: [ProjectSummary] {
        let words = search.lowercased().split(separator: " ")
        let matching = index.projects.filter { p in words.allSatisfy { p.name.lowercased().contains($0) } }
        if mode == "list" { return matching.sorted(using: listOrder) }
        return sort == "name"
            ? matching.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            : matching.sorted { $0.sortModified > $1.sortModified }
    }

    var body: some View {
        VStack(spacing: 0) {
            if index.projects.isEmpty && !index.loading {
                emptyState
            } else if mode == "list" {
                list
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.windowBackground))
        .toolbar { toolbar }
        .navigationTitle("Projects")
        .onAppear { index.refresh() }
        // After a move, and when the drive is plugged in or pulled out, look again.
        .onChange(of: app.moving == nil) { _, done in if done { index.refresh() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in index.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in index.refresh() }
        // Videos dropped here start a new project.
        .dropDestination(for: URL.self) { urls, _ in
            let media = urls.filter { url in
                MediaFiles.importTypes.contains { (UTType(filenameExtension: url.pathExtension) ?? .data).conforms(to: $0) }
            }
            guard !media.isEmpty else { return false }
            Task { await app.createProject(from: media) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).stroke(Color(Theme.accent), lineWidth: 3).padding(8).allowsHitTesting(false)
            }
            if app.importing {
                ProgressView("Making the project…").padding(20)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
            }
        }
        .alert("Rename Project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Move \"\(trashing?.name ?? "")\" to the Trash?",
                            isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
            Button("Move to Trash", role: .destructive) { trash() }
            Button("Cancel", role: .cancel) { trashing = nil }
        } message: {
            Text("The project (its edits, transcripts and caches) goes to the Trash, where it can still be restored. Recordings it only refers to stay where they are; media collected or recorded into the project goes with it.")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if app.hasRealProject {
                Button { app.showingHome = false } label: { Label("Back to \(app.session.project.name)", systemImage: "chevron.left") }
                    .labelStyle(.titleAndIcon)
                    .help("Back to the project you were editing")
            }
        }
        ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color(Theme.secondaryLabel))
                TextField("Search projects", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(width: 260, height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.fieldFill)))
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 12) {
                if mode == "grid" {
                    Picker("Sort", selection: $sort) {
                        Text("Recent").tag("recent")
                        Text("Name").tag("name")
                    }
                    .pickerStyle(.menu).fixedSize()
                    .help("Order of the projects")
                }
                Picker("View", selection: $mode) {
                    Image(systemName: "square.grid.2x2").tag("grid").help("Grid")
                    Image(systemName: "list.bullet").tag("list").help("List")
                }
                .pickerStyle(.segmented).fixedSize()
                .help("Show projects as a grid or a list")
                Button("Open Other…") { app.openProjectPanel() }
                    .help("Open a project from another folder or drive (⇧⌘O)")
            }
            .padding(.horizontal, 6)
        }
        .sharedBackgroundVisibility(.hidden)   // macOS 26: no shared glass capsule behind these
        ToolbarItem(placement: .primaryAction) {
            // New Project makes an empty one (⌘N); the arrow offers starting from recordings.
            Menu {
                Button("New Project from Video…") { app.newProjectFromVideo() }
            } label: {
                Label("New Project", systemImage: "plus")
            } primaryAction: {
                app.namingNewProject = true
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.glassProminent)        // macOS 26's highlighted toolbar button
            .tint(Color(Theme.accent))
            .fixedSize()
            .help("Start a new, empty project (⌘N). The arrow: start from recordings. You can also drop videos here.")
        }
        .sharedBackgroundVisibility(.hidden)
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 22)], spacing: 26) {
                ForEach(shown) { project in
                    ProjectCard(project: project, isOpen: isOpen(project)) { menu(for: project) }
                        .onTapGesture { open(project) }
                        .contextMenu { menu(for: project) }
                }
            }
            .padding(28)
        }
    }

    // MARK: List

    private var list: some View {
        Table(shown, selection: $listSelection, sortOrder: $listOrder) {
            TableColumn("Name", value: \.name) { project in
                HStack(spacing: 10) {
                    ProjectThumbnail(project: project)
                        .frame(width: 64, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text(project.name).fontWeight(isOpen(project) ? .semibold : .regular)
                    if project.offline { OfflineBadge() }
                    if isOpen(project) { Text("Open").font(.system(size: 10)).foregroundStyle(Color(Theme.accent)) }
                }
                .opacity(project.offline ? 0.5 : 1)
            }
            TableColumn("Length", value: \.sortDuration) { project in
                Text(project.duration.map { Timecode.string($0, decimals: 0) } ?? "–").monospacedDigit()
            }
            .width(70)
            TableColumn("Last edited", value: \.sortModified) { project in
                Text(project.modified.map { $0.formatted(.relative(presentation: .named)) } ?? "–")
            }
            .width(120)
            TableColumn("Where", value: \.place.rawValue) { project in
                PlaceBadge(project: project)
            }
            .width(130)
            TableColumn("Location", value: \.location) { project in
                Text(project.location).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1).truncationMode(.middle)
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: ProjectSummary.ID.self) { ids in
            if let id = ids.first, let project = index.projects.first(where: { $0.id == id }) { menu(for: project) }
        } primaryAction: { ids in
            if let id = ids.first, let project = index.projects.first(where: { $0.id == id }) { open(project) }
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(Color(Theme.secondaryLabel))
            Text("No projects yet").font(.system(size: 17, weight: .semibold))
            Text("Start one from a recording, or drop videos here.")
                .foregroundStyle(Color(Theme.secondaryLabel))
            HStack {
                Button { app.namingNewProject = true } label: { Label("New Project", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("New Project from Video…") { app.newProjectFromVideo() }
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Actions

    @ViewBuilder
    private func menu(for project: ProjectSummary) -> some View {
        Button("Open") { open(project) }.disabled(project.offline)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }.disabled(project.offline)
        Button("Copy Link") {
            guard let link = ProjectLink.make(package: project.url) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
        }.disabled(project.offline)
        Divider()
        Button("Rename…") { newName = project.name; renaming = project }.disabled(project.offline)
        Button("Duplicate") { act { try index.duplicate(project) } }.disabled(project.offline)
        Divider()
        // Record and edit on the Mac; move it to the drive when it's done.
        if project.place != .drive {
            Button("Move to Drive") { app.moveProject(at: project.url, to: .drive) }
                .disabled(project.offline || app.moving != nil)
        }
        if project.place != .computer {
            Button("Move to Computer") { app.moveProject(at: project.url, to: .computer) }
                .disabled(project.offline || app.moving != nil)
        }
        Divider()
        if project.offline || project.place == .elsewhere {
            Button("Remove from List") { index.forget(project) }
        }
        Button("Move to Trash…") { trashing = project }.disabled(project.offline)
    }

    private func isOpen(_ project: ProjectSummary) -> Bool { app.isOpen(project.url) }

    private func open(_ project: ProjectSummary) {
        guard !project.offline else { return }
        if isOpen(project) { app.showingHome = false } else { app.open(project.url) }
    }

    private func rename() {
        guard let project = renaming else { return }
        renaming = nil
        act {
            try app.renameProject(at: project.url, to: newName)
            index.refresh()
        }
    }

    private func trash() {
        guard let project = trashing else { return }
        trashing = nil
        let wasOpen = isOpen(project)
        act {
            try index.moveToTrash(project)
            if wasOpen { app.closeProject() }
        }
    }

    private func act(_ body: () throws -> Void) {
        do { try body() } catch { app.session.lastError = error.localizedDescription }
    }
}

/// A project in the grid: its thumbnail, name, length and when it was last edited.
struct ProjectCard<Actions: View>: View {
    let project: ProjectSummary
    let isOpen: Bool
    /// The project's actions (Rename…, Duplicate…), in a ⋯ menu shown on hover.
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProjectThumbnail(project: project)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if let d = project.duration {
                        Text(Timecode.string(d, decimals: 0))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.65)))
                            .padding(6)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isOpen ? Color(Theme.accent) : (hovering ? Color(Theme.controlBorder) : .clear), lineWidth: isOpen ? 2 : 1)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if project.offline { OfflineBadge() }
                    Spacer(minLength: 4)
                    Menu { actions() } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                        .opacity(hovering ? 1 : 0)
                        .help("Rename, duplicate, show in Finder…")
                }
                HStack(spacing: 6) {
                    PlaceBadge(project: project)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
                }
            }
        }
        .opacity(project.offline ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(project.offline ? "Offline: \(project.url.path) isn't there (an unplugged drive?)" : project.url.path)
    }

    private var subtitle: String {
        if isOpen { return "Open now" }
        if project.offline { return project.location }
        return project.modified.map { "Edited " + $0.formatted(.relative(presentation: .named)) } ?? ""
    }
}

/// The project's picture, or a placeholder until it's made.
struct ProjectThumbnail: View {
    let project: ProjectSummary

    var body: some View {
        ZStack {
            Rectangle().fill(Color(Theme.clipBackground))
            if let url = project.thumbnail, let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: project.offline ? "externaldrive.badge.xmark" : "film")
                    .font(.system(size: 22)).foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
        .clipped()
    }
}

/// Where the project's files are: "Computer · 2.3 GB" or "Drive · 9.6 GB".
struct PlaceBadge: View {
    let project: ProjectSummary

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: project.place.symbol).font(.system(size: 9))
            Text([project.place.label, project.sizeText].compactMap { $0 }.joined(separator: " · "))
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(Color(project.place == .drive ? Theme.accent : Theme.secondaryLabel))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(Capsule().fill(Color(Theme.fieldFill)))
        .fixedSize()
        .help(project.place == .drive ? "On the drive: \(project.location)" : project.location)
    }
}

struct OfflineBadge: View {
    var body: some View {
        Text("Offline").font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color(Theme.fieldFill)))
    }
}
