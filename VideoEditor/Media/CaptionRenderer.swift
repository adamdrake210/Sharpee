import CoreGraphics
import CoreImage
import CoreText
import EditorCore
import Foundation
import os

/// Draws caption text into an image with Core Text (design doc §6.1: text is drawn once into a
/// cached image, then placed on each frame).
///
/// The preview and the export use this same code, so captions look identical in both. Sizes
/// scale with the canvas height, so the preview can render at its own (smaller) size and
/// still look like the export.
nonisolated final class CaptionRenderer: @unchecked Sendable {
    static let shared = CaptionRenderer()

    /// A drawn caption. The image has a transparent `margin` around the text (for the outline
    /// and shadow); the text block is centred horizontally.
    struct Rendered: @unchecked Sendable {
        let image: CGImage
        let margin: CGFloat
        /// Where the image goes on the canvas (top-left origin, pixels), for a captions item
        /// whose transform puts the centre of the text at x and its bottom at y.
        func frame(transform: Transform, canvas: CGSize) -> CGRect {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            var x = transform.x * canvas.width - w / 2
            var y = transform.y * canvas.height - h + margin
            // Keep the text on screen.
            x = min(max(x, -margin), canvas.width - w + margin)
            y = min(max(y, -margin), canvas.height - h + margin)
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }

    private struct Key: Hashable {
        let text: String
        let highlight: Int?
        let style: CaptionStyle
        let scale: Double
        let width: Int, height: Int
    }

    // Recently drawn captions. A cue is drawn once and reused for all its frames.
    private let cache = OSAllocatedUnfairLock(initialState: (images: [Key: Rendered](), order: [Key]()))
    private static let cacheSize = 48

    /// Draws `text` (or returns it from the cache). `highlight` is the index of the word to
    /// colour (word-by-word mode); `scale` is the item's size multiplier.
    func render(_ text: String, highlight: Int?, style: CaptionStyle, scale: Double, canvas: CGSize) -> Rendered? {
        guard !text.isEmpty, canvas.width > 0, canvas.height > 0 else { return nil }
        let key = Key(text: text, highlight: highlight, style: style, scale: scale,
                      width: Int(canvas.width), height: Int(canvas.height))
        if let hit = cache.withLock({ $0.images[key] }) { return hit }
        guard let rendered = draw(text, highlight: highlight, style: style, scale: scale, canvas: canvas) else { return nil }
        cache.withLock { c in
            c.images[key] = rendered
            c.order.append(key)
            if c.order.count > Self.cacheSize { c.images[c.order.removeFirst()] = nil }
        }
        return rendered
    }

    // MARK: Drawing

    private func draw(_ text: String, highlight: Int?, style: CaptionStyle, scale: Double, canvas: CGSize) -> Rendered? {
        let unit = min(canvas.width, canvas.height) / 1080 * scale                 // one 1080p pixel
        let fontSize = style.size * unit
        // The style's font (e.g. Manrope), or the system font if it has none or it's missing.
        let font = TitleRenderer.font(style.font, size: fontSize, weight: style.weight)
        let shown = style.uppercase ? text.uppercased() : text
        let words = shown.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }

        // Word-by-word effects on the word being spoken: a box behind it, a line under it,
        // drawn bigger. (Its colour is set in `line`.)
        let highlight = highlight.flatMap { words.indices.contains($0) ? $0 : nil }
        let grow: CGFloat = highlight != nil && style.wordGrow ? 1.15 : 1
        let wordBox = highlight != nil ? style.wordBoxColor : nil

        // Measure every word and the space, then break into lines of balanced width.
        let fill = Self.color(style.color), accent = Self.color(style.highlightColor)
        let clear = CGColor(gray: 0, alpha: 0)
        /// Where a word starts and ends in the string of the line `range` (UTF-16 units).
        func span(of word: Int, in range: Range<Int>) -> NSRange {
            var location = 0
            for i in range.lowerBound..<word { location += (words[i] as NSString).length + 1 }
            return NSRange(location: location, length: (words[word] as NSString).length)
        }
        /// How wide a word is on its own.
        func wordWidth(_ i: Int) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(
                string: words[i], attributes: [kCTFontAttributeName as NSAttributedString.Key: font])), nil, nil, nil))
        }
        /// Extra room on each side of the spoken word, so a bigger word or its box doesn't
        /// touch the words next to it.
        let room: CGFloat = highlight.map { h in
            wordWidth(h) * (grow - 1) / 2 + (wordBox != nil ? fontSize * 0.12 : 0)
        } ?? 0
        /// A line of words (only the outline if `stroke`). A grown spoken word is left out
        /// (drawn clear, keeping its place) and drawn on its own, bigger, by `drawGrown`.
        /// `spaced: false` leaves out the room around the spoken word, so where lines break
        /// doesn't change from word to word.
        func line(_ range: Range<Int>, stroke: Bool, spaced: Bool = true) -> CTLine {
            let s = NSMutableAttributedString(string: words[range].joined(separator: " "))
            let all = NSRange(location: 0, length: s.length)
            let key = { (k: CFString) in k as NSAttributedString.Key }
            s.addAttribute(key(kCTFontAttributeName), value: font, range: all)
            if stroke {
                // A positive stroke width draws only the outline. It's a percentage of the
                // font size and is centred on the letter edge, so double it.
                s.addAttribute(key(kCTStrokeWidthAttributeName), value: style.outlineWidth * unit * 2 / fontSize * 100, range: all)
                s.addAttribute(key(kCTStrokeColorAttributeName), value: Self.color(style.outlineColor), range: all)
            } else {
                s.addAttribute(key(kCTForegroundColorAttributeName), value: fill, range: all)
            }
            if let h = highlight, range.contains(h) {
                let r = span(of: h, in: range)
                if spaced, room > 0 {
                    // Kerning after a character widens the gap after it: the last letter of the
                    // word before (Core Text ignores kerning on the space itself), and the
                    // word's own last letter.
                    if r.location > 1 { s.addAttribute(key(kCTKernAttributeName), value: room, range: NSRange(location: r.location - 2, length: 1)) }
                    s.addAttribute(key(kCTKernAttributeName), value: room, range: NSRange(location: r.location + r.length - 1, length: 1))
                }
                if grow != 1 {
                    s.addAttribute(key(stroke ? kCTStrokeColorAttributeName : kCTForegroundColorAttributeName), value: clear, range: r)
                } else if !stroke {
                    s.addAttribute(key(kCTForegroundColorAttributeName), value: accent, range: r)
                }
            }
            return CTLineCreateWithAttributedString(s)
        }
        func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

        let maxWidth = style.maxWidth * canvas.width
        let lines = Self.balancedLines(count: words.count, maxWidth: maxWidth) { width(line($0, stroke: false, spaced: false)) }

        // Sizes.
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line(0..<1, stroke: false), &ascent, &descent, &leading)
        let lineHeight = (ascent + descent) * 1.12
        let lineWidths = lines.map { width(line($0, stroke: false)) }
        let blockWidth = lineWidths.max() ?? 0
        let blockHeight = lineHeight * CGFloat(lines.count)
        let boxPadX = style.boxColor == nil ? 0 : fontSize * 0.45
        let boxPadY = style.boxColor == nil ? 0 : fontSize * 0.2
        // Room around the text for the outline and shadow, and in word-by-word mode for a
        // grown word or a word box at the edge (the same for every word, so captions don't jump).
        let effectRoom = style.mode == .wordByWord
            ? fontSize * ((style.wordGrow ? 0.12 : 0) + (style.wordBoxColor != nil ? 0.2 : 0)) : 0
        let margin = ceil(style.outlineWidth * unit + (style.shadow ? 10 * unit : 0) + 2 + effectRoom)
        let w = Int(ceil(blockWidth + 2 * boxPadX + 2 * margin))
        let h = Int(ceil(blockHeight + 2 * boxPadY + 2 * margin))

        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setShouldSmoothFonts(false)

        // The box behind the text.
        if let box = style.boxColor {
            let rect = CGRect(x: margin, y: margin, width: blockWidth + 2 * boxPadX, height: blockHeight + 2 * boxPadY)
            ctx.setFillColor(Self.color(box, alpha: style.boxOpacity))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: fontSize * 0.22, cornerHeight: fontSize * 0.22, transform: nil))
            ctx.fillPath()
        }

        // Where each line starts: its left end on the baseline (Core Graphics' y axis points up).
        func origin(_ i: Int) -> CGPoint {
            let x = margin + boxPadX + (blockWidth - lineWidths[i]) / 2
            let baseline = CGFloat(h) - margin - boxPadY - lineHeight * CGFloat(i) - (lineHeight - (ascent + descent)) / 2 - ascent
            return CGPoint(x: x, y: baseline)
        }
        func eachLine(_ body: (Range<Int>, CGPoint) -> Void) {
            for (i, range) in lines.enumerated() { body(range, origin(i)) }
        }

        // The spoken word: its line, where it sits (bigger if grown) and its own baseline.
        var spoken: (rect: CGRect, baseline: CGFloat)?
        if let hl = highlight, let i = lines.firstIndex(where: { $0.contains(hl) }) {
            let p = origin(i), l = line(lines[i], stroke: false), r = span(of: hl, in: lines[i])
            let x0 = CTLineGetOffsetForStringIndex(l, r.location, nil)
            let plain = CGRect(x: p.x + x0, y: p.y - descent, width: wordWidth(hl), height: ascent + descent)
            // Grown about its centre.
            let rect = plain.insetBy(dx: -plain.width * (grow - 1) / 2, dy: -plain.height * (grow - 1) / 2)
            spoken = (rect, rect.minY + descent * grow)
        }
        // The spoken word on its own, bigger (outline or letters).
        func drawGrown(stroke: Bool) {
            guard grow != 1, let hl = highlight, let spoken else { return }
            let s = NSMutableAttributedString(string: words[hl])
            let all = NSRange(location: 0, length: s.length)
            s.addAttribute(kCTFontAttributeName as NSAttributedString.Key, value: font, range: all)
            if stroke {
                s.addAttribute(kCTStrokeWidthAttributeName as NSAttributedString.Key,
                               value: style.outlineWidth * unit * 2 / fontSize * 100, range: all)
                s.addAttribute(kCTStrokeColorAttributeName as NSAttributedString.Key, value: Self.color(style.outlineColor), range: all)
            } else {
                s.addAttribute(kCTForegroundColorAttributeName as NSAttributedString.Key, value: accent, range: all)
            }
            ctx.saveGState()
            ctx.translateBy(x: spoken.rect.minX, y: spoken.baseline)
            ctx.scaleBy(x: grow, y: grow)
            ctx.textPosition = .zero
            CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            ctx.restoreGState()
        }

        // A rounded box behind the spoken word.
        if let wordBox, let spoken {
            let rect = spoken.rect.insetBy(dx: -fontSize * 0.16 * grow, dy: -fontSize * 0.05 * grow)
            ctx.setFillColor(Self.color(wordBox))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: fontSize * 0.16, cornerHeight: fontSize * 0.16, transform: nil))
            ctx.fillPath()
        }

        if style.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -2 * unit), blur: 8 * unit,
                          color: CGColor(gray: 0, alpha: 0.75))
        }
        if style.outlineWidth > 0 {
            ctx.setLineJoin(.round)
            eachLine { range, p in ctx.textPosition = p; CTLineDraw(line(range, stroke: true), ctx) }
            drawGrown(stroke: true)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)        // the outline already carries it
        }
        eachLine { range, p in ctx.textPosition = p; CTLineDraw(line(range, stroke: false), ctx) }
        drawGrown(stroke: false)

        // A line under the spoken word, in its colour.
        if style.wordUnderline, let spoken {
            let thickness = max(2 * unit, fontSize * 0.07) * grow
            ctx.setFillColor(accent)
            ctx.fill(CGRect(x: spoken.rect.minX, y: spoken.baseline - fontSize * 0.1 * grow - thickness,
                            width: spoken.rect.width, height: thickness))
        }

        guard let image = ctx.makeImage() else { return nil }
        return Rendered(image: image, margin: margin)
    }

    /// Splits words into as few lines as fit `maxWidth`, with similar widths (so a two-line
    /// caption doesn't have one long and one very short line).
    static func balancedLines(count: Int, maxWidth: CGFloat, width: (Range<Int>) -> CGFloat) -> [Range<Int>] {
        let total = width(0..<count)
        var n = max(1, Int(ceil(total / maxWidth)))
        while true {
            // Greedy: fill each line up to the average width, never past maxWidth.
            let target = min(maxWidth, total / CGFloat(n) * 1.08)
            var lines: [Range<Int>] = [], start = 0
            for i in 0..<count where i > start {
                if width(start..<(i + 1)) > target {
                    lines.append(start..<i); start = i
                }
            }
            lines.append(start..<count)
            if lines.count <= n || n >= count { return lines }
            n += 1
        }
    }

    // MARK: Helpers

    /// The system font (SF Pro) at a weight on Core Text's scale (0 regular … 0.62 black).
    static func font(size: CGFloat, weight: Double) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)!
        let traits = [kCTFontWeightTrait: weight] as CFDictionary
        let desc = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base),
                                                            [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(desc, size, nil)
    }

    /// "#RRGGBB" → colour.
    static func color(_ hex: String, alpha: Double = 1) -> CGColor {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt32(digits, radix: 16) ?? 0xFFFFFF
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}

/// Every caption and title to draw on the video, prepared once from the project so the
/// compositor (which runs off the main thread) can look them up by time without touching the
/// project. Used for export; the preview draws the same images as views, so they can be
/// selected and dragged.
nonisolated final class CaptionOverlays: @unchecked Sendable {
    struct Track {
        let cues: [CaptionCue]
        let style: CaptionStyle
        let transform: Transform
        /// Its layer's place in the stack (see LayerOverlays.Overlay.depth).
        var depth = 0
    }
    struct Title {
        let time: TimeRange
        let text: String
        let style: TitleStyle
        let transform: Transform
        let animateIn: TextAnimation?
        let animateOut: TextAnimation?
        var depth = 0
    }
    /// Back to front.
    let tracks: [Track]
    /// Back to front. On the same layer, drawn under the captions.
    let titles: [Title]
    /// Every layer with text on it.
    let depths: Set<Int>

    init(tracks: [Track], titles: [Title] = []) {
        self.tracks = tracks; self.titles = titles
        depths = Set(tracks.map(\.depth) + titles.map(\.depth))
    }

    /// Collects the captions items of a video that are drawn on it, and its titles; only the
    /// items in `only`, if given (the preview's text under pictures).
    @MainActor
    convenience init(project: Project, resolved: ResolvedVideo, only: Set<ItemID>? = nil) {
        var tracks: [Track] = []
        var titles: [Title] = []
        for (depth, layer) in resolved.video.layers.enumerated() {
            for item in layer.items where only?.contains(item.id) ?? true {
                switch item.content {
                case .captions(let c) where c.onVideo:
                    tracks.append(Track(cues: CaptionCues.cues(item: item, captions: c, resolved: resolved, project: project),
                                        style: c.style, transform: item.transform, depth: depth))
                case .title(let text, _):
                    if let time = resolved.itemTimes[item.id], time.end > time.start, let style = item.titleLook {
                        titles.append(Title(time: time, text: text, style: style, transform: item.transform,
                                            animateIn: item.animateIn, animateOut: item.animateOut, depth: depth))
                    }
                default:
                    break
                }
            }
        }
        self.init(tracks: tracks, titles: titles)
    }

    var isEmpty: Bool { titles.isEmpty && tracks.allSatisfy { $0.cues.isEmpty } }

    /// The titles and captions on layer `depth` showing at timeline time `t`, as one image over
    /// a transparent canvas (Core Image coordinates: origin at the bottom-left).
    func image(at t: Double, depth: Int, canvas: CGSize) -> CIImage? {
        var result: CIImage?
        for title in titles where title.depth == depth && title.time.start <= t && t < title.time.end {
            // In/out animation: fade, grow from its centre, move into place, focus, type out.
            let a = TextAnimation.state(at: t - title.time.start, length: title.time.duration,
                                        in: title.animateIn, out: title.animateOut)
            guard a.opacity > 0.001,
                  let r = TitleRenderer.shared.render(title.text, style: title.style, scale: title.transform.scale,
                                                      canvas: canvas, reveal: a.reveal) else { continue }
            let f = r.frame(transform: title.transform, canvas: canvas)
            let unit = min(canvas.width, canvas.height) / 1080
            let cx = f.midX, cy = canvas.height - f.midY        // centre, Core Image coordinates
            var placed = CIImage(cgImage: r.image)
                .transformed(by: CGAffineTransform(translationX: f.minX, y: canvas.height - f.maxY))
            if a.scale != 1 {
                placed = placed.transformed(by: CGAffineTransform(translationX: -cx, y: -cy)
                    .concatenating(CGAffineTransform(scaleX: a.scale, y: a.scale))
                    .concatenating(CGAffineTransform(translationX: cx, y: cy)))
            }
            if a.rise != 0 || a.shift != 0 {
                placed = placed.transformed(by: CGAffineTransform(translationX: a.shift * unit, y: a.rise * unit))
            }
            if a.blur > 0.1 { placed = placed.applyingGaussianBlur(sigma: a.blur * unit / 2) }
            if a.opacity < 1 {
                placed = placed.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a.opacity)])
            }
            result = result.map { placed.composited(over: $0) } ?? placed
        }
        for track in tracks where track.depth == depth {
            guard let cue = CaptionCues.cue(at: t, in: track.cues) else { continue }
            let highlight = track.style.mode == .wordByWord ? cue.word(at: t) : nil
            guard let r = CaptionRenderer.shared.render(cue.text, highlight: highlight, style: track.style,
                                                        scale: track.transform.scale, canvas: canvas) else { continue }
            let f = r.frame(transform: track.transform, canvas: canvas)
            let placed = CIImage(cgImage: r.image)
                .transformed(by: CGAffineTransform(translationX: f.minX, y: canvas.height - f.maxY))
            result = result.map { placed.composited(over: $0) } ?? placed
        }
        return result
    }
}
