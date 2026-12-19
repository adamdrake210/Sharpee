import SwiftUI
import EditorCore

// The sidebar's sections as grids of small tiles (2026-12-19, Adam: "grid layout is much better,
// can we do it for Takes, Sounds and music, Combos, Title styles, Caption styles and layouts and
// Text animations"). Takes use the media grid (`MediaTileGrid`, with thumbnails and hover-play);
// the rest use `SidebarTileGrid` below, with a small picture of each style.

/// A grid of tiles: a picture, a name underneath, a star for the default. Click or double-click
/// does something; right-click gives the menu for the tile under the pointer.
struct SidebarTileGrid<Item: Identifiable, Picture: View, MenuItems: View>: View {
    let items: [Item]
    let name: (Item) -> String
    var help: (Item) -> String = { _ in "" }
    /// Drawn with the accent ring (e.g. the combo the selected item came from).
    var highlighted: (Item) -> Bool = { _ in false }
    /// The default (new titles get this style, …): a star in the corner.
    var star: (Item) -> Bool = { _ in false }
    var onTap: ((Item) -> Void)?
    var onDoubleTap: ((Item) -> Void)?
    /// The picture inside the tile's 16:9 box.
    @ViewBuilder let picture: (Item) -> Picture
    @ViewBuilder let menu: (Item) -> MenuItems
    /// The tile under the pointer (right-click acts on it).
    @State private var hovered: Item.ID?

    var body: some View {
        // Smaller tiles than the media grid: three across in a normal sidebar.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                tile(item)
            }
        }
        // One menu for the whole grid, for the tile under the pointer: a menu on each tile shows
        // the same tile's menu for all of them (the grid is one row of the sidebar's List; see
        // `MediaTileGrid`).
        .contextMenu {
            if let item = MediaGridFilter.menuTarget(hovered: hovered, in: items) {
                Text(name(item))
                menu(item)
            }
        }
        .padding(.vertical, 4)
    }

    private func tile(_ item: Item) -> some View {
        let lit = hovered == item.id || highlighted(item)
        return VStack(alignment: .leading, spacing: 3) {
            Color(white: 0.3)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { picture(item) }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(alignment: .topTrailing) {
                    if star(item) {
                        Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.yellow).padding(3)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(lit ? Color(Theme.accent) : Color(Theme.separator), lineWidth: lit ? 1.5 : 0.5))
            Text(name(item)).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        // (Double-click first: SwiftUI waits to see whether a click becomes a double-click.)
        .onTapGesture(count: 2) { onDoubleTap?(item) }
        .onTapGesture { onTap?(item) }
        .help(help(item))
    }
}

// MARK: - Takes

/// Everything recorded in this project (REC-002), even takes that were undone, as a grid:
/// newest first, hover to watch, click to go to it in the video (or preview it if it isn't in
/// this video). "Not used" marks takes in no video.
struct TakesGrid: View {
    let session: EditorSession
    let takes: [Take]
    let sidebarSearch: String
    private let thumbnails = MediaThumbnails.shared
    @State private var renaming: Take?
    @State private var newName = ""

    var body: some View {
        MediaTileGrid(tiles: takes.map(tile), sidebarSearch: sidebarSearch, noun: "takes",
                      emptyText: "Nothing recorded yet (⌘⇧R)",
                      onTap: { tile in
                          guard let take = takes.first(where: { $0.id == tile.id }),
                                let t = session.firstTime(of: take) else { return false }
                          session.seek(to: t)
                          return true
                      }) { tile, preview in
            if let take = takes.first(where: { $0.id == tile.id }) {
                if take.mode == .voice {
                    Button("Add as Voiceover at the Playhead") { session.placeTakeAgain(take, asScene: false) }
                } else {
                    Menu("Add to Timeline") {
                        Button("As a New Scene at the Playhead") { session.placeTakeAgain(take, asScene: true) }
                        Button("On a Layer at the Playhead") { session.placeTakeAgain(take, asScene: false) }
                    }
                }
                Button("Preview", action: preview).disabled(!tile.playable)
                Button("Rename…") { newName = take.title; renaming = take }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(take.files) }
            }
        }
        // Thumbnails and lengths, made once per file.
        .task(id: takes.map(\.id)) {
            for take in takes { if let file = take.files.first { await thumbnails.load(file, isVideo: true) } }
        }
        .alert("Rename Take", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let take = renaming { session.renameTake(take, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its recordings in this project take the new name too. The files keep theirs.")
        }
    }

    private func tile(_ take: Take) -> GridTile {
        let file = take.files.first
        let used = session.videos(using: take)
        return Self.tile(for: take, usedIn: used.map(\.name), here: used.contains { $0.id == session.videoID },
                         thumbnail: file.flatMap { thumbnails.images[$0] }, length: file.flatMap { thumbnails.lengths[$0] })
    }

    /// A take as a tile. `usedIn`: the videos it's in; `here`: it's in the open one.
    static func tile(for take: Take, usedIn: [String], here: Bool, thumbnail: NSImage?, length: Double?) -> GridTile {
        let about = [take.mode.name, take.date.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · ")
        return GridTile(id: take.id, name: take.title, url: take.files.first, isVideo: take.mode != .voice, added: take.date,
                        symbol: symbol(take.mode), thumbnail: thumbnail, corner: length.map(MediaLibrary.duration),
                        help: here ? "\(take.title) · \(about). Click to go to it in the video."
                            : "\(take.title) · \(about). Not in this video: click to preview it, right-click ▸ Add to Timeline to put it back.",
                        isSound: take.mode == .voice,
                        badge: here ? nil : usedIn.isEmpty ? "Not used" : "In \(usedIn.joined(separator: ", "))",
                        warning: usedIn.isEmpty)
    }

    static func symbol(_ mode: Recorder.Mode) -> String {
        switch mode {
        case .camera: "person.crop.rectangle"
        case .screenAndCamera: "rectangle.inset.bottomright.filled"
        case .phoneAndCamera: "iphone"
        case .screenOnly: "display"
        case .voice: "mic"
        }
    }
}

// MARK: - Combos

/// Combos (FLOW-001): saved groups of items, for every project. Double-click to insert.
struct CombosGrid: View {
    let session: EditorSession
    let combos: [Combo]
    private let store = ComboStore.shared

    var body: some View {
        SidebarTileGrid(items: combos, name: \.name,
                        help: { "\($0.name): \($0.summary). Double-click to insert at the playhead (or over the selected words)." },
                        highlighted: { session.selectedItem?.item.comboName == $0.name },
                        onDoubleTap: { session.insertCombo($0.id) }) { combo in
            VStack(spacing: 2) {
                Image(systemName: "square.3.layers.3d").font(.system(size: 13))
                Text(combo.summary).font(.system(size: 8.5)).lineLimit(2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(4)
            .overlay(alignment: .topLeading) {
                if let n = store.hotkey(for: combo.id) {
                    Text("⌃\(n)").font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                        .padding(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        } menu: { combo in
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

// MARK: - Title styles

/// Title styles (QUICK-005): click one to use it on the selected title, or to add a title in it.
/// The star is the default for new titles.
struct TitleStylesGrid: View {
    let session: EditorSession
    let styles: [TitleStyle]

    /// The selected item, if it's a title.
    private var selectedTitle: Item? {
        guard case .item(let id) = session.selection, let item = session.video.item(id)?.item,
              item.titleLook != nil else { return nil }
        return item
    }

    var body: some View {
        let _ = session.libraryVersion          // redraw when the default or saved styles change
        SidebarTileGrid(items: styles.map { Named($0) }, name: \.name,
                        help: { _ in selectedTitle == nil ? "Click to add a title in this style at the playhead"
                                                          : "Click to use this style on the selected title" },
                        star: { TitleLibrary.isDefault($0.name) },
                        onTap: { use($0.value) }) { named in
            if let r = TitleRenderer.shared.render("Aa", style: named.value, scale: 1, canvas: CGSize(width: 330, height: 330)) {
                Image(decorative: r.image, scale: 2).resizable().scaledToFit().padding(5)
            }
        } menu: { named in
            let style = named.value
            Button("Add Title in This Style") { session.addTitle(style: style) }.disabled(!session.canAddTitle)
            if let title = selectedTitle {
                Button("Use on Selected Title") { apply(style, to: title) }
            }
            Divider()
            Button("Make Default") { TitleLibrary.setDefault(style.name); session.libraryVersion += 1 }
                .disabled(TitleLibrary.isDefault(style.name))
            if TitleLibrary.isSaved(style.name) {
                Button(TitleStyle.builtIn(named: style.name) != nil ? "Restore Built-in Style" : "Delete Style", role: .destructive) {
                    TitleLibrary.delete(style.name); session.libraryVersion += 1
                }
            }
        }
    }

    private func use(_ style: TitleStyle) {
        if let title = selectedTitle { apply(style, to: title) } else if session.canAddTitle { session.addTitle(style: style) }
    }

    private func apply(_ style: TitleStyle, to title: Item) {
        var changed = title
        changed.setTitleLook(style)
        session.updateItem(changed, label: "Title style")
    }
}

// MARK: - Caption styles

/// Caption styles (CAP-004, LIB-009): click one to use it on the selected captions, or to
/// caption the selected words in it.
struct CaptionStylesGrid: View {
    let session: EditorSession
    let styles: [CaptionStyle]

    var body: some View {
        let _ = session.libraryVersion
        let short = session.video.kind == .short
        SidebarTileGrid(items: styles.map { Named($0) }, name: \.name,
                        help: { _ in session.selectedCaptions.isEmpty ? "Select words, then click to caption them in this style"
                                                                      : "Click to use this style on the selected captions" },
                        star: { CaptionLibrary.isDefault($0.name, translated: false, short: short) },
                        onTap: { if session.canUseCaptionStyle { session.useCaptionStyle($0.value) } }) { named in
            CaptionStyleSwatch(style: named.value)
        } menu: { named in
            let style = named.value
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
            .disabled(CaptionLibrary.isDefault(style.name, translated: false, short: short))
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

/// "Aa" in a caption style's font, colour and box (the tile is the dark background).
struct CaptionStyleSwatch: View {
    let style: CaptionStyle

    var body: some View {
        // Core Text's weight scale (0 regular … 0.62 black) to SwiftUI's named weights.
        let weight: Font.Weight = style.weight >= 0.5 ? .heavy : style.weight >= 0.35 ? .bold
            : style.weight >= 0.2 ? .semibold : .regular
        let font = style.font.map { Font.custom($0, size: 14).weight(weight) } ?? .system(size: 14, weight: weight)
        Text(style.uppercase ? "AA" : "Aa")
            .font(font)
            .foregroundStyle(Color(nsColor: NSColor(hex: style.color)))
            .padding(.horizontal, 4)
            .background(style.boxColor.map { Color(nsColor: NSColor(hex: $0)).opacity(style.boxOpacity) } ?? .clear)
            .shadow(color: style.shadow ? .black.opacity(0.6) : .clear, radius: 1, y: 1)
    }
}

// MARK: - Text animations

/// Text animations (CAP-008, LIB-009): how titles come in and go out. Click to use one on the
/// selected titles (and for new titles).
struct TextAnimationsGrid: View {
    let session: EditorSession
    let templates: [TextAnimationTemplate]

    var body: some View {
        let _ = session.libraryVersion
        SidebarTileGrid(items: templates.map { Named($0) }, name: \.name,
                        help: { $0.value.summary + (session.selectedTitles.isEmpty ? ". Click: new titles get this animation"
                                                    : ". Click to use it on the selected titles (new titles get it too)") },
                        star: { TextAnimationLibrary.isDefault($0.value) },
                        onTap: { session.useAnimation($0.value) }) { named in
            VStack(spacing: 2) {
                Image(systemName: "wand.and.sparkles").font(.system(size: 12))
                Text(named.value.summary).font(.system(size: 8.5)).lineLimit(2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(4)
        } menu: { named in
            let template = named.value
            Button("Use on Selected Titles") { session.useAnimation(template) }.disabled(session.selectedTitles.isEmpty)
            Button("Use for New Titles") {
                EditorSession.lastTitleAnimation = (template.animateIn, template.animateOut); session.libraryVersion += 1
            }
            .disabled(TextAnimationLibrary.isDefault(template))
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

// MARK: - Camera layouts

/// Camera layouts (REC-006): how the camera shows over a screen recording. Click to use one on
/// the selected camera, or the camera bubble at the playhead.
struct CameraLayoutsGrid: View {
    let session: EditorSession
    let layouts: [CameraLayout]

    var body: some View {
        let _ = session.libraryVersion
        SidebarTileGrid(items: layouts.map { Named($0) }, name: \.name,
                        help: { "\($0.value.summary). Click to use it on the selected camera, or the camera bubble at the playhead." },
                        star: { CameraLayoutLibrary.isDefault($0.name) },
                        onTap: { use($0.value) }) { named in
            LayoutDiagram(layout: named.value)
        } menu: { named in
            let layout = named.value
            Button("Use on Camera") { use(layout) }
            Button("Use for New Recordings") { CameraLayoutLibrary.setDefault(layout.name); session.libraryVersion += 1 }
                .disabled(CameraLayoutLibrary.isDefault(layout.name))
            if CameraLayoutLibrary.isSaved(layout.name) {
                Divider()
                Button(CameraLayout.builtIn(named: layout.name) != nil ? "Restore Built-in Layout" : "Delete Layout", role: .destructive) {
                    CameraLayoutLibrary.delete(layout.name); session.libraryVersion += 1
                }
            }
        }
    }

    private func use(_ layout: CameraLayout) {
        if session.applyLayout(layout) == 0, session.layoutTargets.isEmpty {
            session.lastError = "Select a camera on a layer, or put the playhead where a camera bubble shows, then click the layout."
        }
    }
}

// MARK: -

/// A style, layout or animation in a grid: they're told apart by name, so the name is the id.
struct Named<Value>: Identifiable {
    let value: Value
    let name: String
    var id: String { name }
}

extension Named where Value == TitleStyle { init(_ v: TitleStyle) { self.init(value: v, name: v.name) } }
extension Named where Value == CaptionStyle { init(_ v: CaptionStyle) { self.init(value: v, name: v.name) } }
extension Named where Value == TextAnimationTemplate { init(_ v: TextAnimationTemplate) { self.init(value: v, name: v.name) } }
extension Named where Value == CameraLayout { init(_ v: CameraLayout) { self.init(value: v, name: v.name) } }
