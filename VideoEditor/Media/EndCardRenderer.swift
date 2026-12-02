import AppKit
import ImageIO
import UniformTypeIdentifiers
import EditorCore

/// The old end card settings (once in Settings ▸ General), kept in the app's preferences.
/// They're only read to make the "End Card" combo the first time (`EndCardRenderer.makeCombo`).
@MainActor
enum EndCardStore {
    private static let key = "EndCard"

    static var card: EndCard {
        guard let data = UserDefaults.standard.data(forKey: key),
              let card = try? JSONDecoder().decode(EndCard.self, from: data) else { return EndCard() }
        return card
    }
}

/// Makes the "End Card" combo: a picture of the background colour (in
/// `~/Library/Application Support/VideoEditor/EndCards`; `-EndCardsFolder <path>` for testing)
/// as a scene, with the two lines as titles centred on a Short's frame.
enum EndCardRenderer {
    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: "EndCardsFolder") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return URL.applicationSupportDirectory.appending(path: "VideoEditor/EndCards")
    }

    /// The frame the card is laid out for: a Short (it fills any frame, being one colour).
    static let canvas = CGSize(width: 1080, height: 1920)

    /// The combo for a card, or nil if the background couldn't be drawn.
    static func makeCombo(from card: EndCard) -> Combo? {
        guard let background = try? background(card.background) else { return nil }
        // Titles are placed by their top-left corner (fractions of the frame): measure each
        // line, then centre them as one block, the second line a little under the first.
        func size(_ text: String, _ style: TitleStyle) -> CGSize {
            guard let r = TitleRenderer.shared.render(text, style: style, scale: 1, canvas: canvas) else { return .zero }
            return CGSize(width: CGFloat(r.image.width) - 2 * r.margin, height: CGFloat(r.image.height) - 2 * r.margin)
        }
        let t = size(card.title, card.titleStyle)
        let s = card.subtitle.isEmpty ? .zero : size(card.subtitle, card.subtitleStyle)
        let gap = s == .zero ? 0 : card.subtitleSize * 0.4
        let top = (canvas.height - (t.height + gap + s.height)) / 2
        let titleAt = Transform(x: (canvas.width - t.width) / 2 / canvas.width, y: top / canvas.height)
        let subtitleAt = Transform(x: (canvas.width - s.width) / 2 / canvas.width, y: (top + t.height + gap) / canvas.height)
        return Combo(name: EndCard.comboName, fragment: card.fragment(background: background, titleAt: titleAt, subtitleAt: subtitleAt))
    }

    /// A picture of one colour (drawn once per colour), as a still image source.
    static func background(_ hex: String) throws -> SourceMedia {
        let w = Int(canvas.width), h = Int(canvas.height)
        let url = folder.appending(path: "background-\(hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()).png")
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw CocoaError(.fileWriteUnknown) }
            ctx.setFillColor(color(hex))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            guard let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        }
        return SourceMedia(name: "End card background.png", location: .referenced(path: url.path, bookmark: nil),
                           kind: .image, duration: SourceMedia.stillDuration, fps: 30, pixelWidth: w, pixelHeight: h)
    }

    /// "#EA3323" → a colour (white if it can't be read).
    static func color(_ hex: String) -> CGColor {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return CGColor(gray: 1, alpha: 1) }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
