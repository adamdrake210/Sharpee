import Foundation

/// A combo (FLOW-001): a named group of items saved for reuse in every project, e.g.
/// "Title + quiet boom" = a title in a style and a sound effect at its start. It's a saved
/// copy of some items (`Fragment`), inserted at the playhead or fitted to a selection.
public struct Combo: Codable, Sendable, Identifiable, Hashable {
    public var id = UUID()
    public var name: String
    public var fragment: Fragment
    public var created = Date()
    /// When it was last inserted, and how often: the palette shows recent ones first.
    public var lastUsed: Date?
    public var useCount = 0

    public init(name: String, fragment: Fragment) {
        self.name = name; self.fragment = fragment
    }

    /// "Title, sound": what's in it, for the library list.
    public var summary: String {
        let names = fragment.parts.reversed().map { part -> String in      // front layer first
            switch part.item.content {
            case .title: "title"
            case .image: "image"
            case .sound: "sound"
            case .captions: "captions"
            case .media: switch part.source?.kind {
                case .audio: part.layerKind == .music ? "music" : "sound"
                case .image: "image"
                default: "video"
                }
            }
        }
        let scenes = Array(repeating: "scene", count: fragment.scenes.count)
        return (scenes + names).joined(separator: " + ").capitalizedFirst
    }

    /// The combos matching a search (every word of it in the name, any case), most recently
    /// used (or made) first. An empty search gives them all.
    public static func search(_ combos: [Combo], for query: String) -> [Combo] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return combos
            .filter { combo in words.allSatisfy { combo.name.lowercased().contains($0) } }
            .sorted { ($0.lastUsed ?? $0.created) > ($1.lastUsed ?? $1.created) }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
