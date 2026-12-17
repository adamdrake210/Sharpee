import SwiftUI
import EditorCore

/// Camera layouts (REC-006, brief §5.6) for every project, like `TitleLibrary`: the built-in
/// ones plus Adam's saved ones (stored in the app's preferences as JSON), and the one new
/// Screen & Camera takes get.
enum CameraLayoutLibrary {
    private static let savedKey = "CameraLayouts"
    private static let defaultKey = "CameraLayoutDefault"

    /// Saved layouts (in the order saved). A saved one with a built-in name replaces it.
    static var saved: [CameraLayout] {
        get {
            guard let data = UserDefaults.app.data(forKey: savedKey) else { return [] }
            return (try? JSONDecoder().decode([CameraLayout].self, from: data)) ?? []
        }
        set { UserDefaults.app.set(try? JSONEncoder().encode(newValue), forKey: savedKey) }
    }

    /// Every layout to choose from: built-ins first, then saved ones.
    static var all: [CameraLayout] {
        let saved = saved
        let builtIn = CameraLayout.builtIn.map { b in saved.first { $0.name == b.name } ?? b }
        return builtIn + saved.filter { CameraLayout.builtIn(named: $0.name) == nil }
    }

    static func layout(named name: String?) -> CameraLayout? {
        guard let name else { return nil }
        return all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func isSaved(_ name: String) -> Bool { saved.contains { $0.name == name } }

    static func save(_ layout: CameraLayout) {
        var list = saved
        if let i = list.firstIndex(where: { $0.name == layout.name }) { list[i] = layout } else { list.append(layout) }
        saved = list
    }

    static func delete(_ name: String) {
        saved.removeAll { $0.name == name }
        if UserDefaults.app.string(forKey: defaultKey) == name { UserDefaults.app.removeObject(forKey: defaultKey) }
    }

    /// "Layout 1", "Layout 2"…: the first name not taken.
    static var nextName: String {
        var n = 1
        while layout(named: "Layout \(n)") != nil { n += 1 }
        return "Layout \(n)"
    }

    /// The layout new Screen & Camera takes (and camera takes on a layer) get.
    static var defaultLayout: CameraLayout { layout(named: UserDefaults.app.string(forKey: defaultKey)) ?? .standard }
    /// The layout new Phone & Camera takes get: "Phone + circle" (or a saved layout by that name).
    static var phoneLayout: CameraLayout { layout(named: CameraLayout.phoneName) ?? .phone }
    static func setDefault(_ name: String) { UserDefaults.app.set(name, forKey: defaultKey) }
    static func isDefault(_ name: String) -> Bool { defaultLayout.name == name }
}

extension EditorSession {
    /// Height ÷ width in pixels of a layer video's own picture (16:9 if unknown).
    func pictureAspect(_ item: Item) -> Double {
        guard case .media(let id, _) = item.content, let s = project.source(id), s.pixelWidth > 0, s.pixelHeight > 0 else {
            return 9.0 / 16
        }
        return Double(s.pixelHeight) / Double(s.pixelWidth)
    }

    /// Whether a layout can be used on this item: a camera (or other video) on a layer, not a
    /// screen recording or an image.
    func canUseLayout(_ item: Item) -> Bool {
        guard case .media(let id, _) = item.content, let source = project.source(id) else { return false }
        return source.kind == .camera || source.kind == .clip
    }

    /// What a layout clicked in the library goes on: the selected cameras on layers, or else the
    /// cameras on layers showing at the playhead (e.g. a Screen & Camera take's bubble).
    var layoutTargets: [Item] {
        let selected = selectedItemIDs.compactMap { video.item($0)?.item }.filter(canUseLayout)
        if !selected.isEmpty { return selected }
        return video.layers.filter { !$0.kind.isAudio }.flatMap(\.items).filter { item in
            guard canUseLayout(item), let t = resolved.itemTimes[item.id], t.contains(playhead),
                  case .media(let id, _) = item.content else { return false }
            return project.source(id)?.kind == .camera
        }
    }

    /// Lays out the cameras (`layoutTargets`) like `layout`, as one undo step. Returns how many.
    @discardableResult
    func applyLayout(_ layout: CameraLayout, to items: [Item]? = nil) -> Int {
        let targets = items ?? layoutTargets
        let changed = targets.map { layout.apply(to: $0, aspect: pictureAspect($0), canvas: video.canvas) }
            .filter { new in targets.first { $0.id == new.id } != new }
        if !changed.isEmpty { perform(changed.map { .updateItem(videoID, $0) }, label: "Layout: \(layout.name)") }
        return changed.count
    }

    /// Saves how a camera is laid out now as a library layout.
    @discardableResult
    func saveLayout(of item: Item, name: String) -> CameraLayout {
        let layout = CameraLayout.of(item, aspect: pictureAspect(item), canvas: video.canvas, name: name)
        CameraLayoutLibrary.save(layout)
        libraryVersion += 1
        return layout
    }
}

/// The inspector's Layout section for a camera on a layer: pick a library layout, change the
/// shape or corner, or save the way it looks now.
struct LayoutSection: View {
    let session: EditorSession
    let item: Item
    @State private var naming = false
    @State private var newName = ""

    private var current: CameraLayout {
        CameraLayout.of(item, aspect: session.pictureAspect(item), canvas: session.video.canvas, name: "")
    }

    var body: some View {
        let _ = session.libraryVersion
        InspectorSection(title: "Layout") {
            Menu(CameraLayoutLibrary.all.first { $0.apply(to: item, aspect: session.pictureAspect(item), canvas: session.video.canvas) == item }?.name
                 ?? "Custom") {
                ForEach(CameraLayoutLibrary.all, id: \.name) { layout in
                    Button(layout.name) { session.applyLayout(layout, to: [item]) }
                }
            }
            if item.hidesPicture == true {
                Text("The picture is hidden (Screen only); its sound still plays. Pick another layout to show it.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            } else if current.show == .bubble {
                Picker("Shape", selection: Binding(get: { current.shape }, set: { shape in
                    var l = current; l.shape = shape
                    session.applyLayout(l, to: [item])
                })) {
                    ForEach(CameraLayout.Shape.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Corner", selection: Binding(get: { current.corner }, set: { corner in
                    var l = current; l.corner = corner
                    session.applyLayout(l, to: [item])
                })) {
                    ForEach(CameraLayout.Corner.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                // A coloured ring round the bubble (REC-012).
                HStack {
                    Toggle("Ring", isOn: Binding(get: { current.ring != nil }, set: { on in
                        var l = current; l.ring = on ? (l.ring ?? CameraLayout.phone.ring) : nil
                        session.applyLayout(l, to: [item])
                    }))
                    if let ring = current.ring {
                        ColorPicker("Colour", selection: Binding(get: { Color(nsColor: NSColor(hex: ring)) }, set: { colour in
                            var l = current; l.ring = StyleEditing.hex(colour)
                            if l.ring != current.ring { session.applyLayout(l, to: [item]) }
                        }), supportsOpacity: false)
                    }
                }
            }
            Button("Save Layout to Library…") { newName = CameraLayoutLibrary.nextName; naming = true }
                .help("Keep this layout (size, corner, shape) for every project")
        }
        .font(.system(size: 12))
        .alert("Save layout", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { session.saveLayout(of: item, name: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved layouts are in the library for every project. A built-in name replaces that layout.")
        }
    }
}

/// A layout in the library: a small picture of it, its name and what it is, and a star if new
/// recordings get it. Click to use it on the selected camera (or the one at the playhead).
struct CameraLayoutRow: View {
    let session: EditorSession
    let layout: CameraLayout

    var body: some View {
        let _ = session.libraryVersion
        let isDefault = CameraLayoutLibrary.isDefault(layout.name)
        HStack(spacing: 8) {
            LayoutDiagram(layout: layout).frame(width: 48, height: 27)
            VStack(alignment: .leading, spacing: 1) {
                Text(layout.name).font(.system(size: 12)).lineLimit(1)
                Text(layout.summary).font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isDefault {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow).help("New recordings get this layout")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { use() }
        .help("Click to use it on the selected camera, or the camera bubble at the playhead")
        .contextMenu {
            Button("Use on Camera") { use() }
            Button("Use for New Recordings") { CameraLayoutLibrary.setDefault(layout.name); session.libraryVersion += 1 }
                .disabled(isDefault)
            if CameraLayoutLibrary.isSaved(layout.name) {
                Divider()
                Button(CameraLayout.builtIn(named: layout.name) != nil ? "Restore Built-in Layout" : "Delete Layout", role: .destructive) {
                    CameraLayoutLibrary.delete(layout.name); session.libraryVersion += 1
                }
            }
        }
    }

    private func use() {
        if session.applyLayout(layout) == 0, session.layoutTargets.isEmpty {
            session.lastError = "Select a camera on a layer, or put the playhead where a camera bubble shows, then click the layout."
        }
    }
}

/// A tiny 16:9 frame: the screen in grey and where the camera goes.
struct LayoutDiagram: View {
    let layout: CameraLayout

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width, H = geo.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.35))
                switch layout.show {
                case .cameraOnly:
                    RoundedRectangle(cornerRadius: 3).fill(Color(Theme.accent))
                case .screenOnly:
                    EmptyView()
                case .bubble:
                    let item = layout.apply(to: Item(start: .absolute(0), end: .absolute(1), content: .image(name: "")),
                                            aspect: 9.0 / 16, canvas: .landscape)
                    let w = item.transform.scale * W
                    let h = w * item.shownAspect(picture: 9.0 / 16)
                    RoundedRectangle(cornerRadius: (item.shape?.corners ?? 0) * min(w, h))
                        .fill(Color(Theme.accent))
                        .overlay {
                            if let ring = layout.ring {
                                RoundedRectangle(cornerRadius: (item.shape?.corners ?? 0) * min(w, h))
                                    .strokeBorder(Color(nsColor: NSColor(hex: ring)), lineWidth: 1)
                            }
                        }
                        .frame(width: w, height: h)
                        .offset(x: item.transform.x * W, y: item.transform.y * H)
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(Theme.separator), lineWidth: 0.5))
    }
}
