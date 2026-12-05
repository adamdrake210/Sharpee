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
        let text: String, style: TitleStyle, scale: Double, width: Int, height: Int, shown: Int
    }

    // A title is drawn once and reused for all its frames.
    private let cache = OSAllocatedUnfairLock(initialState: (images: [Key: Rendered](), order: [Key]()))
    private static let cacheSize = 48

    /// Draws `text` in `style`. `reveal` (0…1) shows only the first part of the letters, for
    /// the typewriter animation; the title keeps its full size so the box doesn't grow.
    func render(_ text: String, style: TitleStyle, scale: Double, canvas: CGSize, reveal: Double = 1) -> Rendered? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if style.uppercase { text = text.uppercased() }
        guard !text.isEmpty, canvas.width > 0, canvas.height > 0, scale > 0 else { return nil }
        let total = text.count
        let shown = reveal >= 1 ? total : Int((Double(total) * max(0, reveal)).rounded(.down))
        let key = Key(text: text, style: style, scale: scale, width: Int(canvas.width), height: Int(canvas.height), shown: shown)
        if let hit = cache.withLock({ $0.images[key] }) { return hit }
        let unit = min(canvas.width, canvas.height) / 1080 * scale            // one 1080p pixel
        // A set box width is a fraction of the frame's width.
        let boxWidth = style.boxWidth.map { CGFloat($0) * canvas.width }
        guard let drawn = Self.draw(text, shown: shown, style: style, unit: unit, boxWidth: boxWidth) else { return nil }
        cache.withLock { c in
            c.images[key] = drawn
            c.order.append(key)
            if c.order.count > Self.cacheSize { c.images[c.order.removeFirst()] = nil }
        }
        return drawn
    }

    /// The title's width as a fraction of the canvas (for centring it).
    func width(_ text: String, style: TitleStyle, scale: Double, canvas: CGSize) -> Double? {
        guard let r = render(text, style: style, scale: scale, canvas: canvas) else { return nil }
        return (Double(r.image.width) - 2 * r.margin) / canvas.width
    }

    // MARK: Drawing

    /// One function for every style: an optional letter tile on the left, then the text, on a
    /// box or bare (with a shadow, outline or line under it as the style says).
    /// Measurements are from the original built-in styles, in proportion to the letter size.
    /// `boxWidth` (pixels, tile included): the title is exactly that wide and its words wrap
    /// to fit; nil = as wide as its lines.
    private static func draw(_ text: String, shown: Int, style: TitleStyle, unit: CGFloat, boxWidth: CGFloat?) -> Rendered? {
        let size = style.size * unit
        let font = Self.font(style.font, size: size, weight: style.weight)
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // The tile takes the first letter, or what's before " — ".
        var tile: String?
        if style.tileColor != nil, let first = lines.first {
            if let dash = first.range(of: " — ") ?? first.range(of: " - ") {
                tile = String(first[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                lines[0] = String(first[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                tile = String(first.prefix(1))
                var rest = String(first.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let c = rest.first, "—–-".contains(c) { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
                lines[0] = rest
            }
            lines = lines.filter { !$0.isEmpty }
        }

        // Only the first `shown` letters are coloured in (typewriter); the rest are clear, so
        // the layout doesn't move as letters appear.
        var remaining = shown - (tile?.count ?? 0)
        let color = CaptionRenderer.color(style.color)
        func ctLine(_ string: String, font: CTFont, color: CGColor, visible: Int, stroke: CGColor? = nil, strokeWidth: CGFloat = 0) -> CTLine {
            let a = NSMutableAttributedString(string: string, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: color])
            if let stroke {
                // Stroke only, wider than asked: the fill drawn on top covers the inner half.
                a.addAttributes([kCTStrokeColorAttributeName as NSAttributedString.Key: stroke,
                                 kCTStrokeWidthAttributeName as NSAttributedString.Key: strokeWidth], range: NSRange(location: 0, length: a.length))
            }
            let count = (string as NSString).length
            let visibleUTF16 = (String(string.prefix(max(0, visible))) as NSString).length
            if visibleUTF16 < count {
                let clear = CGColor(gray: 0, alpha: 0)
                a.addAttributes([kCTForegroundColorAttributeName as NSAttributedString.Key: clear,
                                 kCTStrokeColorAttributeName as NSAttributedString.Key: clear],
                                range: NSRange(location: visibleUTF16, length: count - visibleUTF16))
            }
            return CTLineCreateWithAttributedString(a)
        }
        let hasBox = style.boxColor != nil
        let padX = !hasBox ? 0 : (tile == nil ? size * 0.96 : size * 0.65)
        let tileWidth = tile == nil ? 0 : size * 2.57
        // With a set width: the room the text has inside the box, and the lines wrapped into it.
        let room = boxWidth.map { max(size, $0 - tileWidth - 2 * padX) }
        var placed: [(text: String, wrapped: Bool)] = []
        for l in lines {
            let pieces = room.map { wrap(l, font: font, width: $0) } ?? [l]
            for (i, piece) in pieces.enumerated() { placed.append((piece, i > 0)) }
        }

        var textLines: [CTLine] = [], outlines: [CTLine] = []
        let strokePercent = style.outlineWidth > 0 ? CGFloat(style.outlineWidth * 2 / max(1, style.size) * 100) : 0
        for (l, wrapped) in placed {
            if wrapped { remaining -= 1 }                     // the space the line broke at
            textLines.append(ctLine(l, font: font, color: color, visible: remaining))
            if strokePercent > 0 {
                outlines.append(ctLine(l, font: font, color: color, visible: remaining,
                                       stroke: CaptionRenderer.color(style.outlineColor), strokeWidth: strokePercent))
            }
            remaining -= l.count
        }

        let lineHeight = size * 1.26
        let textHeight = lineHeight * CGFloat(textLines.count)
        // The text's width: its longest line, or all the room a set width gives (so centred
        // lines centre in the box).
        let textWidth: CGFloat = room ?? (textLines.map { Self.width($0) }.max() ?? 0)
        // A box (or tile) is at least 2.8 letters tall, with 0.76 of a letter above and below.
        let boxed = hasBox || tile != nil
        let height = boxed ? max(size * 2.78, textHeight + size * 1.52) : textHeight
        let bodyWidth = textLines.isEmpty ? 0 : textWidth + 2 * padX
        let ruleSize = CGSize(width: size * 2.2, height: max(2, size * 0.11)), ruleGap = size * 0.26
        let ruleSpace = style.underline ? ruleGap + ruleSize.height : 0
        // Room round the edge for a shadow, an outline or the blur of animations.
        let margin = ceil(max(1, style.shadow ? size * 0.3 + 2 : 0, style.outlineWidth * unit + 2))
        let w = Int(ceil(tileWidth + bodyWidth + 2 * margin)), h = Int(ceil(height + ruleSpace + 2 * margin))
        guard w > 2, h > 2, let ctx = context(w, h) else { return nil }
        let top = CGFloat(h) - margin                                       // Core Graphics: y up

        // The text's own box, and the coloured tile.
        let x0 = margin + tileWidth
        if let box = style.boxColor, bodyWidth > 0 {
            ctx.setFillColor(CaptionRenderer.color(box, alpha: style.boxOpacity))
            ctx.fill(CGRect(x: x0, y: top - height, width: bodyWidth, height: height))
        }
        if let tile, let tileColor = style.tileColor {
            ctx.setFillColor(CaptionRenderer.color(tileColor))
            ctx.fill(CGRect(x: margin, y: top - height, width: tileWidth, height: height))
            let tileFont = Self.font(style.font, size: size * 2, weight: 0.56)
            let tileLine = ctLine(tile, font: tileFont, color: CaptionRenderer.color(style.tileTextColor), visible: shown)
            let lw = width(tileLine)
            // A word in the tile is shrunk to fit.
            if lw > tileWidth * 0.86, tile.count > 1 {
                let smaller = Self.font(style.font, size: size * 2 * tileWidth * 0.86 / lw, weight: 0.56)
                let l = ctLine(tile, font: smaller, color: CaptionRenderer.color(style.tileTextColor), visible: shown)
                drawLines([l], in: ctx, x: margin + (tileWidth - width(l)) / 2, top: top, height: height,
                          lineHeight: size * 2 * tileWidth * 0.86 / lw, blockWidth: nil)
            } else {
                drawLines([tileLine], in: ctx, x: margin + (tileWidth - lw) / 2, top: top, height: height,
                          lineHeight: size * 2, blockWidth: nil)
            }
        }
        if style.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -2 * unit), blur: 10 * unit, color: CGColor(gray: 0, alpha: 0.7))
        }
        let block = style.align == .center ? textWidth : nil
        if !outlines.isEmpty {
            drawLines(outlines, in: ctx, x: x0 + padX, top: top, height: height, lineHeight: lineHeight, blockWidth: block)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)              // the outline casts it
        }
        drawLines(textLines, in: ctx, x: x0 + padX, top: top, height: height, lineHeight: lineHeight, blockWidth: block)
        if style.underline, shown > 0 {
            ctx.setFillColor(color)
            let x = style.align == .center ? x0 + padX + (textWidth - ruleSize.width) / 2 : x0 + padX
            ctx.fill(CGRect(x: x, y: top - height - ruleSpace, width: ruleSize.width, height: ruleSize.height))
        }
        return ctx.makeImage().map { Rendered(image: $0, margin: margin) }
    }

    /// Font families installed on this Mac (read once per launch).
    private static let installedFamilies = Set(CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? [])

    /// The font: `family` (nil = the system font) at a weight on Core Text's −1…1 scale.
    static func font(_ family: String?, size: CGFloat, weight: Double) -> CTFont {
        // No family, or one that isn't installed on this Mac: the system font at that weight
        // (Core Text would otherwise fall back to a regular face, losing the weight).
        guard let family, installedFamilies.contains(family) else { return CaptionRenderer.font(size: size, weight: weight) }
        let attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: family,
                                           kCTFontTraitsAttribute: [kCTFontWeightTrait: weight] as CFDictionary]
        let wanted = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        // Core Text picks the family's face closest to the weight asked for.
        let matched = CTFontDescriptorCreateMatchingFontDescriptor(wanted, Set([kCTFontFamilyNameAttribute as String]) as CFSet) ?? wanted
        let font = CTFontCreateWithFontDescriptor(matched, size, nil)
        // A variable font (one file with a weight slider, like Manrope) has no separate faces
        // to pick from, so Core Text's match is rough: set its weight axis exactly instead.
        guard let axes = CTFontCopyVariationAxes(font) as? [[CFString: Any]],
              let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.uint32Value == weightAxis }),
              let low = (axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue,
              let high = (axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue else { return font }
        let value = min(max(cssWeight(weight), low), high)
        let varied = CTFontDescriptorCreateCopyWithVariation(CTFontCopyFontDescriptor(font),
                                                             NSNumber(value: weightAxis), CGFloat(value))
        return CTFontCreateWithFontDescriptor(varied, size, nil)
    }

    /// The "wght" variation axis ('w','g','h','t' as a number).
    private static let weightAxis: UInt32 = 0x7767_6874

    /// Core Text's weight scale (−0.8 … 0.62) as the usual 100 … 900 font weight (Thin 100,
    /// Extra light 200, Light 300, Regular 400 … Black 900), in between where it falls between.
    static func cssWeight(_ weight: Double) -> Double {
        let points: [(Double, Double)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500),
                                          (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        if weight <= points[0].0 { return points[0].1 }
        for (a, b) in zip(points, points.dropFirst()) where weight <= b.0 {
            return a.1 + (b.1 - a.1) * (weight - a.0) / (b.0 - a.0)
        }
        return points.last!.1
    }

    // MARK: Helpers

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.setShouldSmoothFonts(false)
        return ctx
    }

    private static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    /// Breaks `line` between words into lines no wider than `width` (a single word longer than
    /// that gets a line of its own).
    private static func wrap(_ line: String, font: CTFont, width maxWidth: CGFloat) -> [String] {
        func measure(_ s: String) -> CGFloat {
            width(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font])))
        }
        var result: [String] = []
        var current = ""
        for word in line.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let candidate = current.isEmpty ? word : current + " " + word
            if current.isEmpty || measure(candidate) <= maxWidth {
                current = candidate
            } else {
                result.append(current)
                current = word
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.isEmpty ? [line] : result
    }

    /// Draws lines at `x` (centred in `blockWidth` if given), the block centred vertically in
    /// a box of `height` whose top edge is at `top` (Core Graphics' y axis points up).
    private static func drawLines(_ lines: [CTLine], in ctx: CGContext, x: CGFloat, top: CGFloat,
                                  height: CGFloat, lineHeight: CGFloat, blockWidth: CGFloat?) {
        let blockTop = top - (height - lineHeight * CGFloat(lines.count)) / 2
        for (i, l) in lines.enumerated() {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(l, &ascent, &descent, nil))
            // Centre the letters (cap height to baseline) in the line's slot.
            let slotTop = blockTop - lineHeight * CGFloat(i)
            let baseline = slotTop - (lineHeight + ascent - descent) / 2
            ctx.textPosition = CGPoint(x: x + (blockWidth.map { ($0 - w) / 2 } ?? 0), y: baseline)
            CTLineDraw(l, ctx)
        }
    }
}
