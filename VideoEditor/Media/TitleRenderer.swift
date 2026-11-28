import CoreGraphics
import CoreImage
import CoreText
import EditorCore
import Foundation
import os

/// Draws titles (OVL-013) into an image with Core Text, like `CaptionRenderer` does for
/// captions. The preview shows this image over the picture and the export draws the same
/// image into every frame, so a title looks identical in both.
///
/// Sizes are in 1080p pixels and scale with the canvas height (and the item's size), so the
/// preview can draw at its own smaller size.
nonisolated final class TitleRenderer: @unchecked Sendable {
    static let shared = TitleRenderer()

    /// The built-in styles, as shown in the title inspector.
    static let styles = ["Bold lower · yellow", "Clean lower · white", "Wide bar"]
    static let defaultStyle = styles[0]

    /// A drawn title. The image has a transparent `margin` round it (room for a shadow); the
    /// item's transform puts the top-left of what's inside the margin.
    struct Rendered: @unchecked Sendable {
        let image: CGImage
        let margin: CGFloat
        /// Where the image goes on the canvas (top-left origin, pixels).
        func frame(transform: Transform, canvas: CGSize) -> CGRect {
            CGRect(x: transform.x * canvas.width - margin, y: transform.y * canvas.height - margin,
                   width: CGFloat(image.width), height: CGFloat(image.height))
        }
    }

    private struct Key: Hashable {
        let text: String, style: String, scale: Double, width: Int, height: Int
    }

    // A title is drawn once and reused for all its frames.
    private let cache = OSAllocatedUnfairLock(initialState: (images: [Key: Rendered](), order: [Key]()))
    private static let cacheSize = 24

    func render(_ text: String, style: String, scale: Double, canvas: CGSize) -> Rendered? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canvas.width > 0, canvas.height > 0, scale > 0 else { return nil }
        let key = Key(text: text, style: style, scale: scale, width: Int(canvas.width), height: Int(canvas.height))
        if let hit = cache.withLock({ $0.images[key] }) { return hit }
        let unit = min(canvas.width, canvas.height) / 1080 * scale            // one 1080p pixel
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let drawn: Rendered? = switch style {
        case "Clean lower · white": Self.clean(lines, unit: unit)
        case "Wide bar": Self.bar(lines, unit: unit, tile: nil)
        default: Self.yellow(lines, unit: unit)
        }
        guard let drawn else { return nil }
        cache.withLock { c in
            c.images[key] = drawn
            c.order.append(key)
            if c.order.count > Self.cacheSize { c.images[c.order.removeFirst()] = nil }
        }
        return drawn
    }

    // MARK: Styles

    /// "Bold lower · yellow": the first letter in a yellow tile, the rest on a dark bar
    /// ("Ř — the hardest sound" → tile "Ř", bar "the hardest sound").
    private static func yellow(_ lines: [String], unit: CGFloat) -> Rendered? {
        guard let first = lines.first?.first else { return nil }
        var rest = lines
        rest[0] = String(rest[0].dropFirst()).trimmingCharacters(in: .whitespaces)
        if rest[0].hasPrefix("—") || rest[0].hasPrefix("-") || rest[0].hasPrefix("–") {
            rest[0] = String(rest[0].dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return bar(rest.filter { !$0.isEmpty }, unit: unit, tile: String(first))
    }

    /// White text on a dark bar (82% black), optionally with a yellow letter tile on its left.
    /// One line is 128 px tall; more lines make the bar taller.
    private static func bar(_ lines: [String], unit: CGFloat, tile: String?) -> Rendered? {
        let font = CaptionRenderer.font(size: 46 * unit, weight: 0.4)      // bold
        let textLines = lines.map { line($0, font: font, color: CGColor(gray: 1, alpha: 1)) }
        let lineHeight = 58 * unit
        let height = max(128 * unit, lineHeight * CGFloat(textLines.count) + 70 * unit)
        let padX = (tile == nil ? 44 : 30) * unit
        let textWidth = textLines.map(width).max() ?? 0
        let barWidth = textLines.isEmpty ? 0 : textWidth + 2 * padX
        let tileWidth = tile == nil ? 0 : 118 * unit
        let margin: CGFloat = 1
        let w = Int(ceil(tileWidth + barWidth + 2 * margin)), h = Int(ceil(height + 2 * margin))
        guard w > 2, let ctx = context(w, h) else { return nil }

        if barWidth > 0 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.82))
            ctx.fill(CGRect(x: margin + tileWidth, y: margin, width: barWidth, height: height))
            drawCentred(textLines, in: ctx, x: margin + tileWidth + padX, top: CGFloat(h) - margin,
                        height: height, lineHeight: lineHeight)
        }
        if let tile {
            ctx.setFillColor(CaptionRenderer.color("#FFD60A"))
            ctx.fill(CGRect(x: margin, y: margin, width: tileWidth, height: height))
            let letter = line(tile, font: CaptionRenderer.font(size: 92 * unit, weight: 0.56), color: CGColor(gray: 0, alpha: 1))
            let lw = width(letter)
            drawCentred([letter], in: ctx, x: margin + (tileWidth - lw) / 2, top: CGFloat(h) - margin,
                        height: height, lineHeight: 92 * unit)
        }
        return ctx.makeImage().map { Rendered(image: $0, margin: margin) }
    }

    /// "Clean lower · white": large white text with a soft shadow and a short white rule
    /// under it, no background.
    private static func clean(_ lines: [String], unit: CGFloat) -> Rendered? {
        let font = CaptionRenderer.font(size: 54 * unit, weight: 0.3)      // semibold
        let textLines = lines.map { line($0, font: font, color: CGColor(gray: 1, alpha: 1)) }
        let lineHeight = 66 * unit
        let rule = CGSize(width: 120 * unit, height: 6 * unit), gap = 14 * unit
        let textHeight = lineHeight * CGFloat(textLines.count)
        let margin = ceil(16 * unit + 2)                                   // room for the shadow
        let w = Int(ceil((textLines.map(width).max() ?? 0) + 2 * margin))
        let h = Int(ceil(textHeight + gap + rule.height + 2 * margin))
        guard let ctx = context(w, h) else { return nil }
        ctx.setShadow(offset: CGSize(width: 0, height: -2 * unit), blur: 10 * unit, color: CGColor(gray: 0, alpha: 0.7))
        drawCentred(textLines, in: ctx, x: margin, top: CGFloat(h) - margin, height: textHeight, lineHeight: lineHeight)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: margin, y: margin, width: rule.width, height: rule.height))
        return ctx.makeImage().map { Rendered(image: $0, margin: margin) }
    }

    // MARK: Helpers

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.setShouldSmoothFonts(false)
        return ctx
    }

    private static func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font,
                                                    kCTForegroundColorAttributeName as NSAttributedString.Key: color]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    /// Draws lines left-aligned at `x`, the block centred vertically in a box of `height`
    /// whose top edge is at `top` (Core Graphics' y axis points up).
    private static func drawCentred(_ lines: [CTLine], in ctx: CGContext, x: CGFloat, top: CGFloat,
                                    height: CGFloat, lineHeight: CGFloat) {
        let blockTop = top - (height - lineHeight * CGFloat(lines.count)) / 2
        for (i, l) in lines.enumerated() {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(l, &ascent, &descent, nil)
            // Centre the letters (cap height to baseline) in the line's slot.
            let slotTop = blockTop - lineHeight * CGFloat(i)
            let baseline = slotTop - (lineHeight + ascent - descent) / 2
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(l, ctx)
        }
    }
}
