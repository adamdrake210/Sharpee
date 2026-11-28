import Foundation
import EditorCore

/// Adding titles (OVL-013, QUICK-003): T in the transcript or timeline, or Edit Video ▸ Add Title.
extension EditorSession {
    /// The style new titles get: the one used last (QUICK-005 will add saved styles).
    static var lastTitleStyle: String {
        get { UserDefaults.standard.string(forKey: "TitleLastStyle") ?? TitleRenderer.defaultStyle }
        set { UserDefaults.standard.set(newValue, forKey: "TitleLastStyle") }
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
    func addTitle(text: String = "Title") {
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
        // Lower third, at the title-safe line.
        var item = Item(start: start, end: end, content: .title(text: text, style: Self.lastTitleStyle),
                        transform: Transform(x: 0.07, y: 0.8, scale: 1))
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
}
