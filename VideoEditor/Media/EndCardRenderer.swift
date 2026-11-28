import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import EditorCore

/// The end card settings (Settings ▸ General ▸ End card), kept in the app's preferences.
@MainActor
enum EndCardStore {
    private static let key = "EndCard"

    static var card: EndCard {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let card = try? JSONDecoder().decode(EndCard.self, from: data) else { return EndCard() }
            return card
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

/// Draws an end card as a PNG at a video's exact size (so it's sharp: the compositor shows it
/// 1:1), cached by its settings in `~/Library/Application Support/VideoEditor/EndCards`.
/// (`-EndCardsFolder <path>` uses another folder, for testing.)
nonisolated enum EndCardRenderer {
    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: "EndCardsFolder") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return URL.applicationSupportDirectory.appending(path: "VideoEditor/EndCards")
    }

    /// The card's image file for a frame size, drawn if it isn't there yet.
    static func image(for card: EndCard, width: Int, height: Int) throws -> URL {
        let url = folder.appending(path: card.fileName(width: width, height: height))
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let image = draw(card, width: width, height: height),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// The image source for the card (an image the size of the frame).
    static func source(for card: EndCard, width: Int, height: Int) throws -> SourceMedia {
        let url = try image(for: card, width: width, height: height)
        return SourceMedia(name: "End card.png", location: .referenced(path: url.path, bookmark: nil),
                           kind: .image, duration: SourceMedia.stillDuration, fps: 30, pixelWidth: width, pixelHeight: height)
    }

    /// The card's picture: the colour, the title and below it the subtitle, centred.
    static func draw(_ card: EndCard, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        ctx.setFillColor(color(card.background))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let unit = CGFloat(min(width, height)) / 1080                    // one 1080p pixel
        let title = line(card.title, font: font(card.font, size: card.titleSize * unit, weight: .heavy))
        let subtitle = line(card.subtitle, font: font(card.font, size: card.subtitleSize * unit, weight: .semibold))
        // The two lines as one block, centred (Core Graphics' y axis points up).
        let gap = card.subtitleSize * unit * 0.7
        let th = lineHeight(title), sh = card.subtitle.isEmpty ? 0 : lineHeight(subtitle)
        let top = (CGFloat(height) + th + gap + sh) / 2                     // top of the block
        draw(title, in: ctx, centreX: CGFloat(width) / 2, top: top)
        if !card.subtitle.isEmpty { draw(subtitle, in: ctx, centreX: CGFloat(width) / 2, top: top - th - gap) }
        return ctx.makeImage()
    }

    /// The font family at a weight (Manrope ExtraBold for the title…), or the system font if
    /// that family isn't installed.
    static func font(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if NSFontManager.shared.availableFontFamilies.contains(family) {
            let descriptor = NSFontDescriptor(fontAttributes: [.family: family])
                .addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]])
            if let font = NSFont(descriptor: descriptor, size: size) { return font }
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func isInstalled(_ family: String) -> Bool { NSFontManager.shared.availableFontFamilies.contains(family) }

    private static func line(_ text: String, font: NSFont) -> CTLine {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        return CTLineCreateWithAttributedString(attributed)
    }

    private static func lineHeight(_ line: CTLine) -> CGFloat {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return ascent + descent
    }

    private static func draw(_ line: CTLine, in ctx: CGContext, centreX: CGFloat, top: CGFloat) {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        ctx.textPosition = CGPoint(x: centreX - width / 2, y: top - ascent)
        CTLineDraw(line, ctx)
    }

    /// "#EA3323" → a colour (white if it can't be read).
    static func color(_ hex: String) -> CGColor {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return CGColor(gray: 1, alpha: 1) }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
