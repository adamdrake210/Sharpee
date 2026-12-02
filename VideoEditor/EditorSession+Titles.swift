import Foundation
import EditorCore

/// Saved title styles and the default (QUICK-005), for every project (like `CaptionLibrary`).
/// Saving "Title style 1" from one title lets every later title (in any video or project) use
/// it; the default is the one new titles get.
enum TitleLibrary {
    private static let savedKey = "TitleStyles"
    private static let defaultKey = "TitleDefaultStyle"

    /// Saved styles (in the order saved). A saved style with a built-in name replaces it.
    static var saved: [TitleStyle] {
        get {
            guard let data = UserDefaults.standard.data(forKey: savedKey) else { return [] }
            return (try? JSONDecoder().decode([TitleStyle].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: savedKey) }
    }

    /// Every style to choose from: built-ins first, then saved ones.
    static var all: [TitleStyle] {
        let saved = saved
        let builtIn = TitleStyle.builtIn.map { b in saved.first { $0.name == b.name } ?? b }
        return builtIn + saved.filter { s in !TitleStyle.builtIn.contains { $0.name == s.name } }
    }

    static func style(named name: String?) -> TitleStyle? { all.first { $0.name == name } }

    static func isSaved(_ name: String) -> Bool { saved.contains { $0.name == name } }

    /// Saves (or replaces) a style by name.
    static func save(_ style: TitleStyle) {
        var list = saved
        if let i = list.firstIndex(where: { $0.name == style.name }) { list[i] = style } else { list.append(style) }
        saved = list
    }

    static func delete(_ name: String) {
        saved.removeAll { $0.name == name }
        if UserDefaults.standard.string(forKey: defaultKey) == name { UserDefaults.standard.removeObject(forKey: defaultKey) }
    }

    /// "Title style 1", "Title style 2"…: the first name not taken.
    static var nextName: String {
        var n = 1
        while style(named: "Title style \(n)") != nil { n += 1 }
        return "Title style \(n)"
    }

    /// The style new titles get (Bold lower · yellow until one is chosen).
    static var defaultStyle: TitleStyle {
        style(named: UserDefaults.standard.string(forKey: defaultKey)) ?? .yellowTile
    }

    static func setDefault(_ name: String) { UserDefaults.standard.set(name, forKey: defaultKey) }

    static func isDefault(_ name: String) -> Bool { defaultStyle.name == name }
}

/// Adding titles (OVL-013, QUICK-003): the Title button in the toolbar, T in the transcript or
/// timeline, Edit Video ▸ Add Title, or a style in the library.
extension EditorSession {
    /// A title's look as shown right now: the style being adjusted in the inspector, if any.
    func titleLook(_ item: Item) -> TitleStyle? {
        if let draft = titleStyleDraft, draft.item == item.id {
            var look = draft.style
            look.boxWidth = item.titleWidth
            return look
        }
        return item.titleLook
    }

    /// The in/out animations new titles get: the ones chosen last (Pop in, Fade out at first).
    static var lastTitleAnimation: (in: TextAnimation?, out: TextAnimation?) {
        get {
            let d = UserDefaults.standard
            func read(_ key: String, _ fallback: TextAnimation) -> TextAnimation? {
                guard let raw = d.string(forKey: key) else { return fallback }
                return TextAnimation(rawValue: raw)          // "none" → nil
            }
            return (read("TitleLastIn", .pop), read("TitleLastOut", .fade))
        }
        set {
            UserDefaults.standard.set(newValue.in?.rawValue ?? "none", forKey: "TitleLastIn")
            UserDefaults.standard.set(newValue.out?.rawValue ?? "none", forKey: "TitleLastOut")
        }
    }

    /// How long a title lasts when added at the playhead (with words selected, it lasts as
    /// long as they do).
    static let titleSeconds = 4.0

    var canAddTitle: Bool { resolved.duration > 0 }

    /// A title over the selected words, or at the playhead for 4 s. It's attached to the
    /// words, so it moves with them when earlier parts are cut. The new title is selected, so
    /// its text can be typed straight into the inspector.
    func addTitle(text: String = "Title", style: TitleStyle? = nil) {
        guard canAddTitle else { return }
        let start: Anchor, end: Anchor
        if let (from, through) = selectedWordRange {
            start = .word(from, edge: .start, offset: 0)
            end = .word(through, edge: .end, offset: 0)
        } else {
            let t = min(playhead, max(0, resolved.duration - 0.5))
            start = resolved.anchor(at: t)
            end = switch start {
            case .word(let id, let edge, let offset): .word(id, edge: edge, offset: offset + Self.titleSeconds)
            case .absolute(let s): .absolute(s + Self.titleSeconds)
            }
        }
        let look = style ?? TitleLibrary.defaultStyle
        var item = Item(start: start, end: end, content: .title(text: text, style: look.name))
        item.setTitleLook(look)
        if video.canvas.isVertical {
            // A Short: centred, near the top, below YouTube's top bar (its title, description
            // and buttons cover the bottom).
            item.transform = Transform(x: 0.5, y: 0.12, scale: 1)
            item.transform.x = centredX(text: text, style: look, scale: 1)
        } else {
            // Lower third, at the title-safe line.
            item.transform = Transform(x: 0.07, y: 0.8, scale: 1)
        }
        item.animateIn = Self.lastTitleAnimation.in
        item.animateOut = Self.lastTitleAnimation.out

        // On a titles layer with room for it, or a new one.
        var ops: [EditOperation] = []
        let span = TimeRange(resolved.resolve(start), resolved.resolve(end))
        let free = video.layers.last { layer in
            layer.kind == .title && !layer.items.contains { resolved.itemTimes[$0.id]?.overlaps(span) ?? false }
        }
        let layerID: LayerID
        if let free {
            layerID = free.id
        } else {
            let layer = Layer(name: "Titles", kind: .title)
            layerID = layer.id
            ops.append(.addLayer(videoID, layer))
        }
        ops.append(.insertItem(videoID, layerID, item))
        perform(ops, label: "Add title")
        selection = .item(item.id)
    }

    /// The x (left edge, 0…1) that centres a title across the frame.
    func centredX(text: String, style: TitleStyle, scale: Double) -> Double {
        let canvas = CGSize(width: video.canvas.width, height: video.canvas.height)
        guard let w = TitleRenderer.shared.width(text, style: style, scale: scale, canvas: canvas) else { return 0.07 }
        return max(0, (1 - w) / 2)
    }

    /// Gives every title in the open video this look (one undo step).
    func useTitleStyleOnAllTitles(_ style: TitleStyle) {
        var ops: [EditOperation] = []
        for layer in video.layers {
            for var item in layer.items where item.titleLook != nil && item.titleLook != style {
                item.setTitleLook(style)
                ops.append(.updateItem(videoID, item))
            }
        }
        guard !ops.isEmpty else { return }
        perform(ops, label: "Use \"\(style.name)\" on all titles")
    }
}
