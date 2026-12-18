import SwiftUI
import AVKit
import AVFoundation

/// Which library files the grid shows: the newest first, only the first few until "Show all",
/// filtered by the section's own search and the sidebar's search (both match the name).
enum LibraryGridFilter {
    /// How many show before "Show all".
    static let firstFew = 10

    /// The entries to show, and how many more there are.
    static func shown(_ entries: [MediaLibrary.Entry], search: String, sidebarSearch: String = "",
                      showAll: Bool, limit: Int = firstFew) -> (entries: [MediaLibrary.Entry], more: Int) {
        let words = [search, sidebarSearch].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let matching = entries
            .filter { entry in words.allSatisfy { entry.name.localizedCaseInsensitiveContains($0) } }
            .sorted { $0.added != $1.added ? $0.added > $1.added
                                           : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if showAll || matching.count <= limit { return (matching, 0) }
        return (Array(matching.prefix(limit)), matching.count - limit)
    }
}

/// The library's videos or images as a grid of thumbnails (the newest 10, the rest found by
/// searching or with "Show all"). Hover a video to watch it, muted; click a tile (or right-click
/// ▸ Preview) for a bigger preview with sound. Drag a tile onto the timeline.
struct LibraryMediaGrid: View {
    let session: EditorSession
    let kind: MediaLibrary.Kind
    let library: MediaLibrary
    /// The search at the top of the sidebar (it filters everything).
    let sidebarSearch: String
    @State private var search = ""
    @State private var showAll = false
    /// The tile under the pointer (it plays, and right-click acts on it).
    @State private var hovered: URL?
    /// The tile whose bigger preview is open.
    @State private var previewing: URL?

    var body: some View {
        let all = library.entries.filter { $0.kind == kind }
        let (entries, more) = LibraryGridFilter.shown(all, search: search, sidebarSearch: sidebarSearch, showAll: showAll)
        VStack(alignment: .leading, spacing: 8) {
            if all.count > LibraryGridFilter.firstFew || !search.isEmpty {
                searchField
            }
            if all.isEmpty {
                Text("Drop files here, or click +").foregroundStyle(.secondary).font(.system(size: 12))
            } else if entries.isEmpty {
                Text("No \(kind.title.lowercased()) called “\(search.isEmpty ? sidebarSearch : search)”")
                    .foregroundStyle(.secondary).font(.system(size: 12))
            }
            // Adaptive columns: two in a narrow sidebar, three when it's wide.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 10) {
                ForEach(entries) { entry in
                    LibraryMediaTile(entry: entry, library: library, hovering: hovered == entry.url,
                                     previewing: Binding(get: { previewing == entry.url },
                                                         set: { previewing = $0 ? entry.url : nil })) { inside in
                        if inside { hovered = entry.url } else if hovered == entry.url { hovered = nil }
                    }
                }
            }
            // One right-click menu for the whole grid, for the tile under the pointer. A menu on
            // each tile picked the wrong file: the grid is a single row of the sidebar's List, and
            // a List row with several menus showed the same tile's menu for all of them
            // (2026-12-18: right-clicking "Death Study" inserted "reading").
            .contextMenu {
                if let entry = Self.menuTarget(hovered: hovered, in: entries) {
                    Text(entry.name)
                    InsertIntoTimelineMenu(session: session, entry: entry)
                    Button("Preview") { previewing = entry.url }.disabled(entry.isEmpty)
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                    Button("Move to Trash") { try? library.moveToTrash(entry) }
                }
            }
            if more > 0 {
                Button("Show all \(entries.count + more)") { showAll = true }
                    .buttonStyle(.link).font(.system(size: 11.5))
            } else if showAll && entries.count > LibraryGridFilter.firstFew {
                Button("Show fewer") { showAll = false }
                    .buttonStyle(.link).font(.system(size: 11.5))
            }
        }
        .padding(.vertical, 4)
    }

    /// The file a right-click is for: the one under the pointer (nil if none is).
    static func menuTarget(hovered: URL?, in entries: [MediaLibrary.Entry]) -> MediaLibrary.Entry? {
        guard let hovered else { return nil }
        return entries.first { $0.url == hovered }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel))
            TextField("Search \(kind.title.lowercased())", text: $search).textFieldStyle(.plain).font(.system(size: 12))
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(Color(Theme.secondaryLabel))
                    .help("Clear the search")
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(Theme.fieldFill)))
    }
}

/// One library file in the grid: its thumbnail (playing, muted, while the pointer is on a
/// video), length or size in the corner, and its name underneath.
/// (Hover and preview are kept by the grid, which owns the right-click menu.)
struct LibraryMediaTile: View {
    let entry: MediaLibrary.Entry
    let library: MediaLibrary
    let hovering: Bool
    @Binding var previewing: Bool
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            thumbnail
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(hovering ? Color(Theme.accent) : Color(Theme.separator), lineWidth: hovering ? 1.5 : 0.5))
            Text(entry.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture { if !entry.isEmpty { previewing = true } }
        .popover(isPresented: $previewing, arrowEdge: .trailing) {
            LibraryPreview(entry: entry, details: library.details[entry.url])
        }
        .help(entry.isEmpty
              ? "This file is empty: its copy or download never finished. Move it to the Trash and add the original again."
              : "\(entry.name). Click to preview; drag onto the timeline: onto a scene or between scenes to make it a scene, above the scenes to put it on a layer.")
        // Dragged as a file URL, which the timeline (an AppKit view) accepts.
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
    }

    private var thumbnail: some View {
        ZStack {
            if let image = library.thumbnails[entry.url] {
                Color.black
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color(Theme.clipBackground))
                Image(systemName: entry.isEmpty ? "exclamationmark.triangle.fill" : entry.kind.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(entry.isEmpty ? Color.orange : Color(Theme.secondaryLabel))
            }
            // The video plays while the pointer is on it (like Insert B-roll's results).
            if hovering, entry.kind == .video, !entry.isEmpty, !previewing {
                LoopingPreview(url: entry.url)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let details = library.details[entry.url], entry.kind == .video {
                Text(details)
                    .font(.system(size: 9.5, design: .monospaced))
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .padding(3)
            }
        }
    }
}

/// The bigger preview in a popover: a video plays with sound and controls; an image shows whole.
struct LibraryPreview: View {
    let entry: MediaLibrary.Entry
    let details: String?
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if entry.kind == .video {
                    VideoPlayer(player: player)
                } else if let image = NSImage(contentsOf: entry.url) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 480, height: 270)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(entry.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let details { Text(details).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .onAppear {
            guard entry.kind == .video else { return }
            let player = AVPlayer(url: entry.url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause(); player = nil }
    }
}

/// Right-click a library file ▸ Insert into Timeline: as a new scene at the playhead, or on a
/// layer from the playhead (B-roll over the speech). A sound only goes on a layer.
struct InsertIntoTimelineMenu: View {
    let session: EditorSession
    let entry: MediaLibrary.Entry

    var body: some View {
        if entry.kind == .audio {
            Button("Insert into Timeline at the Playhead") { session.insertLibraryFile(entry.url, asScene: false) }
                .disabled(entry.isEmpty)
        } else {
            Menu("Insert into Timeline") {
                Button("On a Layer at the Playhead (over the speech)") { session.insertLibraryFile(entry.url, asScene: false) }
                Button("As a New Scene at the Playhead") { session.insertLibraryFile(entry.url, asScene: true) }
            }
            .disabled(entry.isEmpty)
        }
    }
}
