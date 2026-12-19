import SwiftUI
import AVKit
import AVFoundation
import EditorCore

/// Anything the sidebar grids sort and search: a name and when it arrived.
protocol GridSortable {
    var name: String { get }
    var added: Date { get }
}
extension MediaLibrary.Entry: GridSortable {}

/// Which files a grid shows: the newest first, only the first few until "Show all", filtered
/// by the grid's own search and the sidebar's search (both match the name).
enum MediaGridFilter {
    /// How many show before "Show all".
    static let firstFew = 10

    /// The entries to show, and how many more there are.
    static func shown<T: GridSortable>(_ entries: [T], search: String, sidebarSearch: String = "",
                                       showAll: Bool, limit: Int = firstFew) -> (entries: [T], more: Int) {
        let words = [search, sidebarSearch].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let matching = entries
            .filter { entry in words.allSatisfy { entry.name.localizedCaseInsensitiveContains($0) } }
            .sorted { $0.added != $1.added ? $0.added > $1.added
                                           : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if showAll || matching.count <= limit { return (matching, 0) }
        return (Array(matching.prefix(limit)), matching.count - limit)
    }

    /// The tile a right-click is for: the one under the pointer (nil if none is).
    static func menuTarget<T: Identifiable>(hovered: T.ID?, in entries: [T]) -> T? {
        guard let hovered else { return nil }
        return entries.first { $0.id == hovered }
    }
}

/// One tile in a sidebar grid: a library file, or one of the project's media.
struct GridTile: Identifiable, GridSortable {
    /// The library file's path, or the project source's ID.
    let id: String
    let name: String
    /// nil: the file can't be found (e.g. its drive isn't plugged in).
    let url: URL?
    let isVideo: Bool
    /// Newest first. Library: when the file came into the folder; project: the import order.
    let added: Date
    /// Shown when there's no thumbnail yet.
    var symbol = "film"
    var thumbnail: NSImage?
    /// The length in the corner ("0:06").
    var corner: String?
    /// A preview (proxy) being made: how far it's got.
    var progress: Double?
    /// 0 bytes: a copy or download that never finished.
    var isEmpty = false
    var help = ""
    /// A sound (no picture): it doesn't play on hover; its preview plays it.
    var isSound = false
    /// A small label at the top left ("Not used"); orange if `warning`.
    var badge: String?
    var warning = false
    /// Hover-play and preview need a file with something in it.
    var playable: Bool { url != nil && !isEmpty }
}

/// Files as a grid of thumbnails (the newest 10, the rest found by searching or with "Show
/// all"). Hover a video to watch it, muted; click a tile (or right-click ▸ Preview) for a bigger
/// preview with sound. Drag a tile onto the timeline. Used for the library's videos and images
/// and for the project's media.
struct MediaTileGrid<MenuItems: View>: View {
    let tiles: [GridTile]
    /// The search at the top of the sidebar (it filters everything).
    let sidebarSearch: String
    /// "videos", "media": for the search field and "No … called".
    let noun: String
    /// Shown when there are no tiles at all.
    let emptyText: String
    /// The right-click menu for a tile; the second argument opens its preview.
    /// What a click does; it returns false to open the preview instead (nil: always the preview).
    var onTap: ((GridTile) -> Bool)?
    @ViewBuilder let menu: (GridTile, @escaping () -> Void) -> MenuItems
    @State private var search = ""
    @State private var showAll = false
    /// The tile under the pointer (it plays, and right-click acts on it).
    @State private var hovered: String?
    /// The tile whose bigger preview is open.
    @State private var previewing: String?

    var body: some View {
        let (shown, more) = MediaGridFilter.shown(tiles, search: search, sidebarSearch: sidebarSearch, showAll: showAll)
        VStack(alignment: .leading, spacing: 8) {
            if tiles.count > MediaGridFilter.firstFew || !search.isEmpty {
                searchField
            }
            if tiles.isEmpty {
                Text(emptyText).foregroundStyle(.secondary).font(.system(size: 12))
            } else if shown.isEmpty {
                Text("No \(noun) called “\(search.isEmpty ? sidebarSearch : search)”")
                    .foregroundStyle(.secondary).font(.system(size: 12))
            }
            // Adaptive columns: two in a narrow sidebar, three when it's wide.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 10) {
                ForEach(shown) { tile in
                    MediaTile(tile: tile, hovering: hovered == tile.id, onTap: onTap.map { tap in { tap(tile) } },
                              previewing: Binding(get: { previewing == tile.id },
                                                  set: { previewing = $0 ? tile.id : nil })) { inside in
                        if inside { hovered = tile.id } else if hovered == tile.id { hovered = nil }
                    }
                }
            }
            // One right-click menu for the whole grid, for the tile under the pointer. A menu on
            // each tile picked the wrong file: the grid is a single row of the sidebar's List, and
            // a List row with several menus showed the same tile's menu for all of them
            // (2026-12-18: right-clicking "Death Study" inserted "reading").
            .contextMenu {
                if let tile = MediaGridFilter.menuTarget(hovered: hovered, in: shown) {
                    Text(tile.name)
                    menu(tile) { previewing = tile.id }
                }
            }
            if more > 0 {
                Button("Show all \(shown.count + more)") { showAll = true }
                    .buttonStyle(.link).font(.system(size: 11.5))
            } else if showAll && shown.count > MediaGridFilter.firstFew {
                Button("Show fewer") { showAll = false }
                    .buttonStyle(.link).font(.system(size: 11.5))
            }
        }
        .padding(.vertical, 4)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel))
            TextField("Search \(noun)", text: $search).textFieldStyle(.plain).font(.system(size: 12))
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

/// The library's videos, images or sounds as a grid.
struct LibraryMediaGrid: View {
    let session: EditorSession
    let kind: MediaLibrary.Kind
    let library: MediaLibrary
    let sidebarSearch: String

    var body: some View {
        let entries = library.entries.filter { $0.kind == kind }
        MediaTileGrid(tiles: entries.map { Self.tile($0, thumbnail: library.thumbnails[$0.url], details: library.details[$0.url]) }, sidebarSearch: sidebarSearch, noun: kind.title.lowercased(),
                      emptyText: "Drop files here, or click +") { tile, preview in
            if let entry = entries.first(where: { $0.url.path == tile.id }) {
                InsertIntoTimelineMenu(session: session, entry: entry)
                Button("Preview", action: preview).disabled(entry.isEmpty)
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                Button("Move to Trash") { try? library.moveToTrash(entry) }
            }
        }
    }

    /// A library file as a tile; `details` is its length ("0:06") or size ("1920×1080").
    static func tile(_ entry: MediaLibrary.Entry, thumbnail: NSImage?, details: String?) -> GridTile {
        GridTile(id: entry.url.path, name: entry.name, url: entry.url, isVideo: entry.kind == .video,
                 added: entry.added, symbol: entry.kind.symbol, thumbnail: thumbnail,
                 corner: entry.kind != .image ? details : nil, isEmpty: entry.isEmpty,
                 help: entry.isEmpty
                    ? "This file is empty: its copy or download never finished. Move it to the Trash and add the original again."
                    : entry.kind == .audio
                    ? "\(entry.name). Click to listen; drag onto the timeline to put it on a layer."
                    : "\(entry.name). Click to preview; drag onto the timeline: onto a scene or between scenes to make it a scene, above the scenes to put it on a layer.",
                 isSound: entry.kind == .audio)
    }
}

/// The project's own media (everything imported or recorded, except sounds) as a grid, like the
/// library's (2026-12-19, Adam: the long list meant a lot of scrolling).
struct ProjectMediaGrid: View {
    let session: EditorSession
    let sidebarSearch: String
    private let thumbnails = MediaThumbnails.shared

    var body: some View {
        let sources = Self.shownSources(session.project.sources)
        // Where each file is now (nil if its drive is unplugged). Looked up once per redraw:
        // the sidebar only redraws when the project changes.
        let urls = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, MediaFiles.url(for: $0, package: session.packageURL)) })
        let tiles = sources.enumerated().map { index, source in
            let url = urls[source.id] ?? nil
            return Self.tile(for: source, order: index, url: url, thumbnail: url.flatMap { thumbnails.images[$0] })
        }
        MediaTileGrid(tiles: tiles, sidebarSearch: sidebarSearch, noun: "media",
                      emptyText: "Nothing yet: record (⌘⇧R), or drop files onto the timeline") { tile, preview in
            if let source = sources.first(where: { $0.id.uuid.uuidString == tile.id }) {
                Menu("Add to Timeline") {
                    Button("On a Layer at the Playhead (over the speech)") { session.addToTimeline(source, asScene: false) }
                    Button("As a New Scene at the Playhead") { session.addToTimeline(source, asScene: true) }
                }
                Button("Preview", action: preview).disabled(!tile.playable)
                if let url = tile.url {
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
        // Make thumbnails for files that don't have one yet (each file once).
        .task(id: tiles.compactMap(\.url)) {
            for tile in tiles { if let url = tile.url { await thumbnails.load(url, isVideo: tile.isVideo) } }
        }
    }

    /// The project's media the grid shows: not sounds (they're under the timeline's layers),
    /// not the blank "recording" behind inserted scenes.
    static func shownSources(_ sources: [SourceMedia]) -> [SourceMedia] {
        sources.filter { $0.kind != .audio && !$0.isBlank }
    }

    /// A project file as a tile. `order` is its place in the project's list: later ones were
    /// added later, so they sort first.
    static func tile(for source: SourceMedia, order: Int, url: URL?, thumbnail: NSImage?) -> GridTile {
        let isVideo = source.kind != .image
        var progress: Double?
        if case .building(let p) = source.proxy { progress = p }
        return GridTile(id: source.id.uuid.uuidString, name: (source.name as NSString).deletingPathExtension, url: url,
                        isVideo: isVideo, added: Date(timeIntervalSince1970: Double(order)),
                        symbol: source.kind == .screen ? "rectangle.on.rectangle" : source.kind == .image ? "photo" : "person.fill",
                        thumbnail: thumbnail,
                        corner: isVideo ? MediaLibrary.duration(source.duration) : nil,
                        progress: progress,
                        help: url == nil ? "\(source.name): can't find the file. Is its drive plugged in?"
                            : "\(source.name) · \(status(of: source)). Click to preview; drag onto the timeline (onto the scenes for a new scene, above them for a layer), or right-click ▸ Add to Timeline.")
    }

    /// "4K · preview 62%", "Screen · speech-locked", "Image · 1920×1080".
    static func status(of source: SourceMedia) -> String {
        if source.kind == .image { return "Image · \(source.pixelWidth)×\(source.pixelHeight)" }
        if source.kind == .screen { return "Screen · speech-locked" }
        let res = max(source.pixelWidth, source.pixelHeight) > 1920 ? "4K" : "\(min(source.pixelWidth, source.pixelHeight))p"
        switch source.proxy {
        case .notNeeded: return res
        case .building(let p): return "\(res) · preview \(Int(p * 100))%"
        case .ready: return "\(res) · preview ready"
        }
    }
}

/// One tile: its thumbnail (playing, muted, while the pointer is on a video), length in the
/// corner, a bar while its preview is being made, and its name underneath.
/// (Hover and preview are kept by the grid, which owns the right-click menu.)
struct MediaTile: View {
    let tile: GridTile
    let hovering: Bool
    /// What a click does; it returns false to open the preview instead (nil: always the preview).
    var onTap: (() -> Bool)?
    @Binding var previewing: Bool
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            thumbnail
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(hovering ? Color(Theme.accent) : Color(Theme.separator), lineWidth: hovering ? 1.5 : 0.5))
            Text(tile.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture {
            if let onTap, onTap() { return }
            if tile.playable { previewing = true }
        }
        .popover(isPresented: $previewing, arrowEdge: .trailing) {
            if let url = tile.url { MediaPreview(url: url, name: tile.name, isVideo: tile.isVideo || tile.isSound, details: tile.corner) }
        }
        .help(tile.help)
        // Dragged as a file URL, which the timeline (an AppKit view) accepts.
        .onDrag { NSItemProvider(object: (tile.url ?? URL(fileURLWithPath: "/")) as NSURL) }
    }

    private var thumbnail: some View {
        // Every tile is 16:9; the picture goes inside it (`.overlay` + `.clipped` stop a tall
        // picture from making its tile taller). Upright ones (phone recordings) show whole, on
        // black, rather than cropped to a strip of their middle.
        let upright = tile.thumbnail.map { $0.size.height > $0.size.width } ?? false
        return Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = tile.thumbnail {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: upright ? .fit : .fill)
                } else {
                    Rectangle().fill(Color(Theme.clipBackground))
                    Image(systemName: tile.playable ? tile.symbol : "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(tile.playable ? Color(Theme.secondaryLabel) : Color.orange)
                }
            }
            .overlay {
                // The video plays while the pointer is on it (like Insert B-roll's results).
                if hovering, tile.isVideo, !tile.isSound, tile.playable, !previewing, let url = tile.url {
                    LoopingPreview(url: url, fill: !upright)
                }
            }
            .clipped()
        .overlay(alignment: .bottomTrailing) {
            if let corner = tile.corner {
                Text(corner)
                    .font(.system(size: 9.5, design: .monospaced))
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .padding(3)
            }
        }
        .overlay(alignment: .topLeading) {
            if let badge = tile.badge {
                Text(badge)
                    .font(.system(size: 9.5, weight: .medium))
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background((tile.warning ? Color.orange : Color.black.opacity(0.6)), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .padding(3)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress = tile.progress {
                ProgressView(value: progress).progressViewStyle(.linear).controlSize(.mini)
                    .padding(.horizontal, 4).padding(.bottom, 1)
            }
        }
    }
}

/// The bigger preview in a popover: a video plays with sound and controls; an image shows whole.
struct MediaPreview: View {
    let url: URL
    let name: String
    let isVideo: Bool
    let details: String?
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if isVideo {
                    VideoPlayer(player: player)
                } else if let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 480, height: 270)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let details { Text(details).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .onAppear {
            guard isVideo else { return }
            let player = AVPlayer(url: url)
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
