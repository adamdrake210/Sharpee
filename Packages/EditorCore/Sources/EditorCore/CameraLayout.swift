import Foundation

/// The shape a picture on a layer is shown in (REC-006): cut to a box, with rounded corners,
/// e.g. a camera bubble that's a circle.
public struct PictureShape: Codable, Sendable, Hashable {
    /// The box's height ÷ width in pixels. The picture fills it, centred, and what doesn't fit
    /// is cut off. nil = the picture's own shape.
    public var aspect: Double?
    /// How round the corners are, as a fraction of the box's shorter side: 0 = square corners,
    /// 0.5 = fully round (a circle when the box is square).
    public var corners: Double
    /// A coloured line around the edge (e.g. a ring round a circle); nil = none.
    public var ring: Ring?

    /// A line around a shape: its colour ("#RRGGBB") and thickness, as a fraction of the box's
    /// shorter side.
    public struct Ring: Codable, Sendable, Hashable {
        public var colour: String
        public var width: Double
        public static let standardWidth = 0.025
        public init(colour: String, width: Double = Ring.standardWidth) {
            self.colour = colour
            self.width = min(0.2, max(0.005, width))
        }
    }

    public init(aspect: Double? = nil, corners: Double, ring: Ring? = nil) {
        self.aspect = aspect
        self.corners = min(0.5, max(0, corners))
        self.ring = ring
    }

    public static let circle = PictureShape(aspect: 1, corners: 0.5)
    public static let rounded = PictureShape(corners: 0.08)
}

extension Item {
    /// A picture's height ÷ width in pixels as shown: its shape's box, or `picture` (the file's own).
    public func shownAspect(picture: Double) -> Double { shape?.aspect ?? picture }
}

/// A named way to show the camera over a screen recording (REC-006, brief §5.6): a bubble
/// in a corner (its size, margin and shape), the camera full frame, or the screen only. Kept
/// in the library so it can be used in every project, and applied to a camera on a layer in
/// one click. The default one is used for new Screen & Camera takes.
public struct CameraLayout: Codable, Sendable, Hashable {
    public enum Show: String, Codable, Sendable, CaseIterable {
        /// The camera in a corner, over the screen.
        case bubble
        /// The camera fills the frame (the screen is under it).
        case cameraOnly
        /// The camera's picture is hidden; its sound (the microphone) still plays.
        case screenOnly
    }
    public enum Corner: String, Codable, Sendable, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        public var name: String {
            switch self {
            case .topLeft: "Top left"
            case .topRight: "Top right"
            case .bottomLeft: "Bottom left"
            case .bottomRight: "Bottom right"
            }
        }
    }
    public enum Shape: String, Codable, Sendable, CaseIterable {
        case rounded, circle, square
        public var name: String { rawValue.capitalized }
        func pictureShape(ring: String?) -> PictureShape? {
            var shape: PictureShape? = switch self {
            case .rounded: .rounded
            case .circle: .circle
            case .square: ring == nil ? nil : PictureShape(corners: 0)
            }
            if let ring { shape?.ring = PictureShape.Ring(colour: ring) }
            return shape
        }
    }

    public var name: String
    public var show: Show = .bubble
    public var corner: Corner = .bottomRight
    /// The bubble's width, as a fraction of the frame's width.
    public var size: Double = 0.3
    /// The gap between the bubble and the frame's edges, as a fraction of the frame's width.
    public var margin: Double = Placement.margin
    public var shape: Shape = .rounded
    /// A ring round the bubble in this colour ("#RRGGBB"); nil = none.
    public var ring: String?

    public static let sizes: ClosedRange<Double> = 0.1...0.6
    public static let margins: ClosedRange<Double> = 0...0.1

    public init(name: String, show: Show = .bubble, corner: Corner = .bottomRight, size: Double = 0.3,
                margin: Double = Placement.margin, shape: Shape = .rounded, ring: String? = nil) {
        self.name = name; self.show = show; self.corner = corner
        self.size = size; self.margin = margin; self.shape = shape; self.ring = ring
    }

    /// `item` (a camera on a layer) laid out like this. `aspect` is its picture's height ÷
    /// width in pixels.
    public func apply(to item: Item, aspect: Double, canvas: Canvas) -> Item {
        var item = item
        switch show {
        case .screenOnly:
            item.hidesPicture = true
        case .cameraOnly:
            item.hidesPicture = nil
            item.shape = nil
            item.transform = Recordings.fitted(aspect: aspect, canvas: canvas)
        case .bubble:
            item.hidesPicture = nil
            item.shape = shape.pictureShape(ring: ring)
            let wide = Double(canvas.width) / Double(max(1, canvas.height))
            let w = min(1, max(0.05, size))
            let h = w * item.shownAspect(picture: aspect) * wide         // as a fraction of the frame's height
            let mx = margin, my = margin * wide                          // the same gap in pixels on both edges
            let left = corner == .topLeft || corner == .bottomLeft
            let top = corner == .topLeft || corner == .topRight
            item.transform = Transform(x: left ? mx : 1 - mx - w, y: top ? my : 1 - my - h, scale: w)
        }
        return item
    }

    /// How `item` is laid out now, as a layout called `name` (to save it to the library).
    public static func of(_ item: Item, aspect: Double, canvas: Canvas, name: String) -> CameraLayout {
        if item.hidesPicture == true { return CameraLayout(name: name, show: .screenOnly) }
        let t = item.transform
        if t.scale >= 0.95 { return CameraLayout(name: name, show: .cameraOnly) }
        let wide = Double(canvas.width) / Double(max(1, canvas.height))
        let h = t.scale * item.shownAspect(picture: aspect) * wide
        let left = t.x + t.scale / 2 < 0.5, top = t.y + h / 2 < 0.5
        let corner: Corner = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        let margin = max(0, left ? t.x : 1 - t.x - t.scale)
        let shape: Shape = switch item.shape {
        case nil: .square
        case let s? where s.aspect == 1 && s.corners >= 0.49: .circle
        case let s?: s.corners > 0 ? .rounded : .square
        }
        return CameraLayout(name: name, corner: corner, size: (t.scale * 1000).rounded() / 1000,
                            margin: (margin * 1000).rounded() / 1000, shape: shape, ring: item.shape?.ring?.colour)
    }

    /// What it looks like, in words ("Circle bubble, bottom right, 17%").
    public var summary: String {
        switch show {
        case .screenOnly: "Screen only (camera hidden, its sound plays)"
        case .cameraOnly: "Camera full frame"
        case .bubble: "\(shape.name) bubble\(ring == nil ? "" : " with a ring"), \(corner.name.lowercased()), \(Int((size * 100).rounded()))%"
        }
    }

    /// The ones the app comes with. The first is the default (REC-006: screen full frame, a
    /// small camera bubble bottom right).
    public static let builtIn: [CameraLayout] = [
        CameraLayout(name: "Screen + bubble"),
        CameraLayout(name: "Screen + circle", size: 0.2, shape: .circle),
        CameraLayout(name: "Large bubble", size: 0.42),
        CameraLayout(name: "Bubble top right", corner: .topRight, size: 0.25),
        CameraLayout(name: "Bubble bottom left", corner: .bottomLeft),
        CameraLayout(name: "Camera only", show: .cameraOnly),
        CameraLayout(name: "Screen only", show: .screenOnly),
        CameraLayout(name: phoneName, size: 0.2, margin: 0.1, shape: .circle, ring: "#8DB255"),
    ]
    public static let standard = builtIn[0]
    /// The layout Phone & Camera takes get (REC-012): the phone's screen in the middle, the
    /// camera in a circle with a green ring on the right. Changing it in the library (saving
    /// a layout with this name) changes what new phone takes get.
    public static let phoneName = "Phone + circle"
    public static let phone = builtIn.first { $0.name == phoneName }!

    public static func builtIn(named name: String) -> CameraLayout? { builtIn.first { $0.name == name } }
}
