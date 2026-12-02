import Foundation

/// How a title looks (QUICK-005): font, size, colours and what's behind the text. A title
/// keeps its own copy (`Item.titleStyle`), so changing or deleting a saved style never changes
/// videos already made. Saved styles and the default for new titles live in the app
/// (`TitleLibrary`), for every project.
public struct TitleStyle: Codable, Sendable, Hashable {
    public enum Align: String, Codable, Sendable, CaseIterable { case left, center }

    public var name: String
    /// The font family, e.g. "Avenir Next"; nil = the system font (SF Pro).
    public var font: String?
    /// Letter size in pixels at 1080p (the title's Scale enlarges it further).
    public var size: Double = 46
    /// 0 (regular) … 0.62 (black); the same scale as Core Text's weight trait.
    public var weight: Double = 0.4
    /// "#RRGGBB" colours.
    public var color: String = "#FFFFFF"
    public var uppercase: Bool = false
    /// How lines of a title with several lines line up.
    public var align: Align = .left
    /// A box behind the text; nil = none.
    public var boxColor: String? = "#000000"
    public var boxOpacity: Double = 0.82
    /// The first letter (or what's before " — ") in a coloured square on the left, e.g.
    /// "Ř — the hardest sound". nil = no tile.
    public var tileColor: String? = nil
    public var tileTextColor: String = "#000000"
    /// A short line under the text, in the text's colour.
    public var underline: Bool = false
    /// Outline around the letters, in pixels at 1080p (0 = none).
    public var outlineWidth: Double = 0
    public var outlineColor: String = "#000000"
    /// A soft dark shadow under the letters.
    public var shadow: Bool = false
    /// The title's box width (a fraction of the frame's width), copied from the title
    /// (`Item.titleWidth`) when it's drawn; nil = as wide as the text. Not saved with a style,
    /// so one title's width doesn't spread to others.
    public var boxWidth: Double? = nil
    /// The widths a title's box can be dragged to.
    public static let widths: ClosedRange<Double> = 0.1...1

    public init(name: String) { self.name = name }

    // Reading a saved style: anything missing (a style saved before an option existed) keeps
    // its default, so old styles and projects always load.
    private enum CodingKeys: String, CodingKey {
        case name, font, size, weight, color, uppercase, align, boxColor, boxOpacity
        case tileColor, tileTextColor, underline, outlineWidth, outlineColor, shadow
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TitleStyle(name: "")
        name = try c.decode(String.self, forKey: .name)
        font = try c.decodeIfPresent(String.self, forKey: .font)
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        weight = try c.decodeIfPresent(Double.self, forKey: .weight) ?? d.weight
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        uppercase = try c.decodeIfPresent(Bool.self, forKey: .uppercase) ?? d.uppercase
        align = try c.decodeIfPresent(Align.self, forKey: .align) ?? d.align
        // No box (or tile) is saved by leaving it out, so a missing one means none.
        boxColor = try c.decodeIfPresent(String.self, forKey: .boxColor)
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? d.boxOpacity
        tileColor = try c.decodeIfPresent(String.self, forKey: .tileColor)
        tileTextColor = try c.decodeIfPresent(String.self, forKey: .tileTextColor) ?? d.tileTextColor
        underline = try c.decodeIfPresent(Bool.self, forKey: .underline) ?? d.underline
        outlineWidth = try c.decodeIfPresent(Double.self, forKey: .outlineWidth) ?? d.outlineWidth
        outlineColor = try c.decodeIfPresent(String.self, forKey: .outlineColor) ?? d.outlineColor
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
    }

    public static let sizes: ClosedRange<Double> = 20...200

    // MARK: Built-in styles (the three the app started with)

    /// The first letter in a yellow tile, the rest white on a dark bar.
    public static let yellowTile: TitleStyle = {
        var s = TitleStyle(name: "Bold lower · yellow")
        s.tileColor = "#FFD60A"
        return s
    }()

    /// Large white text with a soft shadow and a short white line under it, no background.
    public static let cleanWhite: TitleStyle = {
        var s = TitleStyle(name: "Clean lower · white")
        s.size = 54; s.weight = 0.3; s.boxColor = nil; s.shadow = true; s.underline = true
        return s
    }()

    /// White text on a dark bar.
    public static let wideBar = TitleStyle(name: "Wide bar")

    public static let builtIn: [TitleStyle] = [yellowTile, cleanWhite, wideBar]

    public static func builtIn(named name: String) -> TitleStyle? { builtIn.first { $0.name == name } }
}

extension Item {
    /// A title's look: its own copy, or (titles made before styles could be changed) the
    /// built-in style it names. nil for anything that isn't a title.
    public var titleLook: TitleStyle? {
        guard case .title(_, let name) = content else { return nil }
        var look = titleStyle ?? TitleStyle.builtIn(named: name) ?? .yellowTile
        look.boxWidth = titleWidth
        return look
    }

    /// Gives a title a new look (keeping the style's name on the content too, for labels and
    /// the AI's tools).
    public mutating func setTitleLook(_ style: TitleStyle) {
        guard case .title(let text, _) = content else { return }
        content = .title(text: text, style: style.name)
        titleStyle = style
        titleStyle?.boxWidth = nil           // the width is the title's own (`titleWidth`)
    }
}
