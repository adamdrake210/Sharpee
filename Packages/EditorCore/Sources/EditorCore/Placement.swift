import Foundation

/// Named places on the frame for an image or video on a layer ("bottom right"), as used by
/// agents and the command bar (AI-002). Turned into a `Transform` for an item of a given shape.
public enum Placement: String, CaseIterable, Codable, Sendable {
    case topLeft = "top_left", top, topRight = "top_right"
    case left, center, right
    case bottomLeft = "bottom_left", bottom, bottomRight = "bottom_right"
    case fullScreen = "full_screen"

    /// Gap from the frame's edges, as a fraction of its width (the same number of pixels is
    /// used top and bottom).
    public static let margin = 0.03

    /// Where an item goes. `scale` is its width as a fraction of the frame's width;
    /// `aspect` its height divided by its width (in pixels).
    public func transform(scale: Double, aspect: Double, canvas: Canvas) -> Transform {
        if self == .fullScreen { return Transform(x: 0, y: 0, scale: 1) }
        let wide = Double(canvas.width) / Double(max(1, canvas.height))
        let height = scale * aspect * wide                  // as a fraction of the frame's height
        let mx = Self.margin, my = Self.margin * wide
        let x: Double = switch self {
        case .topLeft, .left, .bottomLeft: mx
        case .topRight, .right, .bottomRight: 1 - scale - mx
        default: (1 - scale) / 2
        }
        let y: Double = switch self {
        case .topLeft, .top, .topRight: my
        case .bottomLeft, .bottom, .bottomRight: 1 - height - my
        default: (1 - height) / 2
        }
        return Transform(x: x, y: y, scale: scale)
    }
}
