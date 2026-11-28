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

extension Transform {
    /// The transform after dragging one of the eight selection handles of an image or video
    /// (0–7: top-left, top, top-right, left, right, bottom-left, bottom, bottom-right) by
    /// `dx`, `dy` (fractions of the frame's width and height). The item keeps its shape:
    /// every handle makes it bigger or smaller, and the opposite corner or side stays put
    /// (a middle handle keeps the item centred the other way). `aspect` is the item's height
    /// ÷ width in frame fractions (pixel aspect × frame width ÷ frame height).
    public func resized(handle: Int, dx: Double, dy: Double, aspect: Double) -> Transform {
        let w = scale, h = scale * aspect
        // Which way the handle pulls: -1 = left/top edge, +1 = right/bottom, 0 = middle.
        let sx = [-1, 0, 1, -1, 1, -1, 0, 1][handle], sy = [-1, -1, -1, 0, 0, 1, 1, 1][handle]
        // The new width, from whichever direction the handle moves the box more.
        let fromX = w + Double(sx) * dx, fromY = (h + Double(sy) * dy) / aspect
        var newW: Double
        if sx == 0 { newW = fromY } else if sy == 0 { newW = fromX } else { newW = abs(dx) >= abs(dy) / aspect ? fromX : fromY }
        newW = min(max(newW, 0.03), 2)
        let newH = newW * aspect
        let newX: Double = switch sx { case -1: x + w - newW; case 1: x; default: x + (w - newW) / 2 }
        let newY: Double = switch sy { case -1: y + h - newH; case 1: y; default: y + (h - newH) / 2 }
        return Transform(x: newX, y: newY, scale: newW)
    }
}
