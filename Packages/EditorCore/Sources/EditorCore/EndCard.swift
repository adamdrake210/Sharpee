import Foundation

/// A branded end card for Shorts: a coloured screen for a few seconds with the channel's name
/// and website, e.g. red with "Czech Learner" and "czech-learner.com".
///
/// It lives in the library as the combo "End Card" (FLOW-001): a scene of the background
/// colour with two titles over it, so it's inserted like any combo (and added at the end of
/// new Shorts), and its text, font and colours are changed like any title's. These were once
/// app settings; the saved settings (or these defaults) make that combo the first time.
public struct EndCard: Codable, Sendable, Hashable {
    public var enabled = true
    /// Background colour as "#RRGGBB".
    public var background = "#EA3323"
    public var title = "Czech Learner"
    public var subtitle = "czech-learner.com"
    /// Font family; the system font is used if it isn't installed.
    public var font = "Manrope"
    /// Text sizes in pixels on a frame whose shorter side is 1080.
    public var titleSize = 104.0
    public var subtitleSize = 50.0
    public var seconds = 5.0

    public init() {}

    /// The combo's name.
    public static let comboName = "End Card"

    /// The look of the big line: heavy white text, centred, nothing behind it.
    public var titleStyle: TitleStyle { style("End card title", size: titleSize, weight: 0.56) }
    /// The look of the second line.
    public var subtitleStyle: TitleStyle { style("End card subtitle", size: subtitleSize, weight: 0.3) }

    private func style(_ name: String, size: Double, weight: Double) -> TitleStyle {
        var s = TitleStyle(name: name)
        s.font = font
        s.size = size
        s.weight = weight
        s.color = "#FFFFFF"
        s.align = .center
        s.boxColor = nil
        return s
    }

    /// The card as a combo's contents: the background (an image of the colour) as a scene,
    /// with the two lines as titles over the whole of it, placed at `titleAt` / `subtitleAt`.
    public func fragment(background: SourceMedia, titleAt: Transform, subtitleAt: Transform) -> Fragment {
        let layer = LayerID()
        func part(_ text: String, _ style: TitleStyle, _ at: Transform) -> Fragment.Part {
            var item = Item(start: .absolute(0), end: .absolute(seconds), content: .title(text: text, style: style.name), transform: at)
            item.setTitleLook(style)
            return Fragment.Part(item: item, start: 0, length: seconds, layerID: layer, layerKind: .title,
                                 layerName: "Titles", source: nil)
        }
        var parts = [part(title, titleStyle, titleAt)]
        if !subtitle.isEmpty { parts.append(part(subtitle, subtitleStyle, subtitleAt)) }
        var scene = Segment(source: background.id, range: TimeRange(0, seconds))
        scene.startsScene = true
        return Fragment(parts: parts, scenes: [Fragment.ScenePart(pieces: [scene], start: 0, length: seconds,
                                                                  transitionOut: nil, sources: [background])])
    }
}
