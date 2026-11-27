import AppKit
import EditorCore

// The transcript uses its own small layout engine instead of TextKit.
//
// Why: every word is a token with an ID (selection must map exactly to word ranges), and the
// script mixes text with inline "widgets" (gap pills, cut markers, language tags, anchor
// chips) and full-width blocks (recording dividers, the transcribing placeholder). With
// TextKit 2 each widget would be a text attachment with its own view provider, and mapping
// character ranges back to word IDs adds a second bookkeeping layer. A flat list of boxes is
// simpler: layout is one pass over the tokens (~1 ms for 3,000 words with cached widths),
// hit-testing and drawing only look at the boxes on screen, and moving the current word only
// redraws two small rectangles.

/// Sizes that depend on the pane width (handoff §1 responsive rule, §3.3).
struct TranscriptMetrics {
    let width: CGFloat

    /// Wide pane: paragraph meta goes in a 110 pt left gutter. Narrow: on a line above.
    var usesGutter: Bool { width >= Theme.transcriptGutterBreakpoint }
    /// 16 pt normally, 18 pt on a wide pane (large displays).
    var fontSize: CGFloat { width > 900 ? 18 : 16 }
    /// CSS-style line height 1.8: each line is 1.8 × the font size tall.
    var lineHeight: CGFloat { (fontSize * 1.8).rounded() }
    var paragraphSpacing: CGFloat { usesGutter ? 18 : 14 }

    let paddingTop: CGFloat = 14
    let paddingX: CGFloat = 20
    let paddingBottom: CGFloat = 60
    let gutterGap: CGFloat = 18
    /// Height of the "02:12.6 EN" line above a paragraph in narrow mode (+2 pt gap below).
    let metaLineHeight: CGFloat = 20

    var textX: CGFloat { paddingX + (usesGutter ? Theme.transcriptGutterWidth + gutterGap : 0) }
    var textMaxX: CGFloat { max(textX + 40, width - paddingX) }
}

/// Fonts for one text size. Built once per layout size, never per frame.
struct TranscriptFonts {
    let body: NSFont
    let timecode = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    let tag = NSFont.systemFont(ofSize: 10, weight: .semibold)
    let inlineTag = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
    let chip = NSFont.systemFont(ofSize: 10, weight: .heavy)
    let caption = NSFont.systemFont(ofSize: 11)
    let transcribing = NSFont.systemFont(ofSize: 12)
    /// Height of one line of body text (ascender to descender), used for word boxes.
    let bodyTextHeight: CGFloat

    init(size: CGFloat) {
        body = NSFont.systemFont(ofSize: size)
        bodyTextHeight = ceil(body.ascender - body.descender + body.leading)
    }
}

/// One positioned thing in the transcript.
struct TranscriptBox {
    enum Kind {
        /// `order` is the word's position in play order (0, 1, 2…) — selection uses it.
        case word(id: WordID, text: String, time: TimeRange, order: Int)
        case gap(afterWord: WordID, duration: Double, label: String)
        case cut(CutMarker)
        case languageTag(Language, inline: Bool)
        case timecode(String)
        case anchorChip(LayerKind)
        case divider(String)
        case transcribing(progress: Double)
    }

    var kind: Kind
    /// Where it's drawn, in view coordinates (y grows downwards: the view is flipped).
    var frame: CGRect
    /// Top of the row it belongs to. Increases monotonically through the box list, so drawing
    /// and hit-testing can binary-search for the boxes in a given vertical range.
    var rowTop: CGFloat
    /// Index of the text line, for words and inline widgets (-1 for blocks and meta).
    var line: Int

    var wordID: WordID? { if case .word(let id, _, _, _) = kind { return id }; return nil }
}

/// The result of laying out the script at one width.
struct TranscriptLayout {
    var boxes: [TranscriptBox] = []
    var height: CGFloat = 0
    var metrics = TranscriptMetrics(width: 0)
    var fonts = TranscriptFonts(size: 16)
    /// Word IDs in play order, and the reverse lookups.
    var words: [WordID] = []
    var orderOfWord: [WordID: Int] = [:]
    var boxOfWord: [WordID: Int] = [:]

    /// Index of the first box whose row could overlap `y` (rows are at most ~100 pt tall).
    func firstBoxIndex(atOrAfter y: CGFloat) -> Int {
        let target = y - 120
        var lo = 0, hi = boxes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if boxes[mid].rowTop < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Box indices whose rows fall inside a vertical range (for drawing and hit-testing).
    func boxIndices(in rect: CGRect) -> Range<Int> {
        let start = firstBoxIndex(atOrAfter: rect.minY)
        var end = start
        while end < boxes.count, boxes[end].rowTop <= rect.maxY { end += 1 }
        return start..<end
    }
}

/// Measures text widths and caches them, so re-layout after an edit or resize doesn't
/// re-measure thousands of words.
final class TranscriptMeasurer {
    private var cache: [String: CGFloat] = [:]
    private var cachedFont: NSFont?

    func width(_ text: String, font: NSFont) -> CGFloat {
        if cachedFont != font { cache.removeAll(); cachedFont = font }
        if let w = cache[text] { return w }
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        cache[text] = w
        return w
    }

    /// Uncached measurement for the few non-body strings (tags, timecodes).
    static func width(_ text: String, font: NSFont, kern: CGFloat = 0) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font, .kern: kern]).width)
    }
}

enum TranscriptLayoutBuilder {
    static let gapPillHeight: CGFloat = 19
    static let tagHeight: CGFloat = 17
    static let inlineTagHeight: CGFloat = 15
    static let chipSize: CGFloat = 16
    static let dividerHeight: CGFloat = 16
    static let transcribingHeight: CGFloat = 6 + 14 + 3 * (9 + 10)

    static func gapLabel(_ duration: Double) -> String { String(format: "· %.1fs ·", duration) }

    /// Lays out `tokens` at `width`.
    /// - Parameter anchor: the selected layer item's kind and anchored words, if any; a chip is
    ///   placed before the first anchored word.
    static func build(tokens: [ScriptToken], width: CGFloat,
                      anchor: (kind: LayerKind, words: Set<WordID>)?,
                      measurer: TranscriptMeasurer) -> TranscriptLayout {
        let m = TranscriptMetrics(width: width)
        let fonts = TranscriptFonts(size: m.fontSize)
        var out = TranscriptLayout(metrics: m, fonts: fonts)
        let spaceWidth = measurer.width(" ", font: fonts.body)
        let L = m.lineHeight

        var y = m.paddingTop          // top of the next row
        var lineTop: CGFloat?         // top of the open text line, nil if none
        var lineIndex = -1
        var x = m.textX
        var atLineStart = true
        var suppressSpace = false     // no space before the next item (after a cut or tag)
        var blockCount = 0            // paragraphs and blocks placed so far
        var minYAfterParagraph: CGFloat = 0   // gutter meta can be taller than a 1-line paragraph
        var chipPlaced = false

        func closeLine() {
            if let top = lineTop { y = top + L; lineTop = nil }
        }
        /// Ends the paragraph; in gutter mode its meta (timecode + tag) may be taller.
        func closeParagraph() {
            closeLine()
            y = max(y, minYAfterParagraph)
            minYAfterParagraph = 0
        }
        func openLineIfNeeded() {
            if lineTop == nil {
                lineTop = y; lineIndex += 1; x = m.textX; atLineStart = true
            }
        }
        func startBlock() {
            closeParagraph()
            if blockCount > 0 { y += m.paragraphSpacing }
            blockCount += 1
        }
        /// Places an inline item on the current line, wrapping if needed.
        /// `keepWithNext` is extra width that must fit on the same line (chip + its word).
        func placeInline(_ kind: TranscriptBox.Kind, width w: CGFloat, height h: CGFloat,
                         spaceBefore: Bool, marginLeft: CGFloat = 0, marginRight: CGFloat = 0,
                         yOffset: CGFloat = 0, keepWithNext: CGFloat = 0) {
            openLineIfNeeded()
            var start = x + (spaceBefore && !atLineStart ? spaceWidth : 0) + marginLeft
            if !atLineStart && start + w + keepWithNext > m.textMaxX {
                closeLine(); openLineIfNeeded()
                start = x + marginLeft
            }
            let top = lineTop!
            let mid = top + L / 2
            let frame = CGRect(x: start, y: (mid - h / 2 + yOffset).rounded(), width: w, height: h)
            out.boxes.append(TranscriptBox(kind: kind, frame: frame, rowTop: top, line: lineIndex))
            x = start + w + marginRight
            atLineStart = false
        }

        for (i, token) in tokens.enumerated() {
            switch token {
            case .paragraph(let time, let language):
                startBlock()
                let top = y
                // The transcribing placeholder's paragraph shows only the timecode.
                let next = i + 1 < tokens.count ? tokens[i + 1] : nil
                var showTag = true
                if case .transcribing = next { showTag = false }

                let tc = Timecode.string(time, decimals: 1)
                let tcW = TranscriptMeasurer.width(tc, font: fonts.timecode)
                let tcH: CGFloat = 13
                let tagW = TranscriptMeasurer.width(language.tag, font: fonts.tag, kern: 0.4) + 10
                if m.usesGutter {
                    // Right-aligned in the gutter, tag under the timecode (external mockup).
                    let right = m.paddingX + Theme.transcriptGutterWidth
                    let tcFrame = CGRect(x: right - tcW, y: top + 9, width: tcW, height: tcH)
                    out.boxes.append(TranscriptBox(kind: .timecode(tc), frame: tcFrame, rowTop: top, line: -1))
                    if showTag {
                        let tagFrame = CGRect(x: right - tagW, y: tcFrame.maxY + 5, width: tagW, height: tagHeight)
                        out.boxes.append(TranscriptBox(kind: .languageTag(language, inline: false), frame: tagFrame, rowTop: top, line: -1))
                        minYAfterParagraph = tagFrame.maxY
                    }
                } else {
                    // A small line above the paragraph (laptop mockup).
                    let tcFrame = CGRect(x: m.textX, y: top + (m.metaLineHeight - tcH) / 2, width: tcW, height: tcH)
                    out.boxes.append(TranscriptBox(kind: .timecode(tc), frame: tcFrame, rowTop: top, line: -1))
                    if showTag {
                        let tagFrame = CGRect(x: tcFrame.maxX + 8, y: top + (m.metaLineHeight - tagHeight) / 2,
                                              width: tagW, height: tagHeight)
                        out.boxes.append(TranscriptBox(kind: .languageTag(language, inline: false), frame: tagFrame, rowTop: top, line: -1))
                    }
                    y += m.metaLineHeight + 2
                }
                suppressSpace = true

            case .word(let id, let text, let time):
                let w = measurer.width(text, font: fonts.body)
                if let anchor, !chipPlaced, anchor.words.contains(id) {
                    chipPlaced = true
                    placeInline(.anchorChip(anchor.kind), width: chipSize, height: chipSize,
                                spaceBefore: !suppressSpace, marginRight: 3, yOffset: -1, keepWithNext: w)
                    suppressSpace = true
                }
                let order = out.words.count
                out.words.append(id)
                out.orderOfWord[id] = order
                out.boxOfWord[id] = out.boxes.count
                placeInline(.word(id: id, text: text, time: time, order: order), width: w,
                            height: fonts.bodyTextHeight, spaceBefore: !suppressSpace)
                suppressSpace = false

            case .languageSwitch(let language):
                let w = TranscriptMeasurer.width(language.tag, font: fonts.inlineTag, kern: 0.4) + 8
                placeInline(.languageTag(language, inline: true), width: w, height: inlineTagHeight,
                            spaceBefore: !suppressSpace, marginRight: 4, yOffset: -1)
                suppressSpace = true

            case .gap(let afterWord, let duration):
                let label = gapLabel(duration)
                let w = TranscriptMeasurer.width(label, font: fonts.timecode) + 14
                placeInline(.gap(afterWord: afterWord, duration: duration, label: label), width: w,
                            height: gapPillHeight, spaceBefore: !suppressSpace, marginLeft: 2, marginRight: 2, yOffset: 0)
                suppressSpace = false

            case .cut(let marker):
                placeInline(.cut(marker), width: 3, height: 15, spaceBefore: false,
                            marginLeft: 5, marginRight: 5, yOffset: 1)
                suppressSpace = true

            case .recordingDivider(_, let number, let name):
                startBlock()
                let frame = CGRect(x: m.textX, y: y, width: m.textMaxX - m.textX, height: dividerHeight)
                out.boxes.append(TranscriptBox(kind: .divider(number == 0 ? name : "Recording \(number) · \(name)"), frame: frame, rowTop: y, line: -1))
                y += dividerHeight
                minYAfterParagraph = 0

            case .transcribing(_, let progress):
                closeParagraph()
                let frame = CGRect(x: m.textX, y: y, width: m.textMaxX - m.textX, height: transcribingHeight)
                out.boxes.append(TranscriptBox(kind: .transcribing(progress: progress), frame: frame, rowTop: y, line: -1))
                y += transcribingHeight
                minYAfterParagraph = 0
            }
        }
        closeParagraph()
        out.height = ceil(y + m.paddingBottom)
        return out
    }
}
