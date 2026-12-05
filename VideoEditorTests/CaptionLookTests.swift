import CoreGraphics
import CoreText
import Testing
import EditorCore
@testable import VideoEditor

/// Caption fonts and the word-by-word effects on the spoken word.
@Suite struct CaptionLookTests {
    @Test func lightWeightsMapToTheUsualFontWeights() {
        #expect(TitleRenderer.cssWeight(-0.8) == 100)      // Thin
        #expect(TitleRenderer.cssWeight(-0.6) == 200)      // Extra light
        #expect(TitleRenderer.cssWeight(0) == 400)
        #expect(TitleRenderer.cssWeight(0.62) == 900)
        #expect(TitleRenderer.cssWeight(-0.5) == 250)      // in between
    }

    @Test func aMissingFontFallsBackToTheSystemFont() {
        let font = TitleRenderer.font("No Such Font 123", size: 40, weight: 0.3)
        #expect(!(CTFontCopyFamilyName(font) as String).contains("No Such Font"))
    }

    /// How many pixels of a colour (roughly) an image has.
    private func count(_ image: CGImage, r: Int, g: Int, b: Int) -> Int {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: px.count, by: 4)
        where px[i + 3] > 250 && abs(Int(px[i]) - r) < 30 && abs(Int(px[i + 1]) - g) < 30 && abs(Int(px[i + 2]) - b) < 30 { n += 1 }
        return n
    }

    @Test func theSpokenWordCanHaveABoxAnUnderlineAndGrow() throws {
        var plain = CaptionStyle(name: "t")
        plain.mode = .wordByWord; plain.shadow = false
        plain.highlightColor = "#FF0000"
        let canvas = CGSize(width: 1920, height: 1080)
        let text = "hello there world"
        let base = try #require(CaptionRenderer.shared.render(text, highlight: 1, style: plain, scale: 1, canvas: canvas))

        var boxed = plain; boxed.wordBoxColor = "#00FF00"
        let withBox = try #require(CaptionRenderer.shared.render(text, highlight: 1, style: boxed, scale: 1, canvas: canvas))
        #expect(count(base.image, r: 0, g: 255, b: 0) == 0)
        #expect(count(withBox.image, r: 0, g: 255, b: 0) > 1000)          // a green box behind "there"

        var underlined = plain; underlined.wordUnderline = true
        let withLine = try #require(CaptionRenderer.shared.render(text, highlight: 1, style: underlined, scale: 1, canvas: canvas))
        #expect(count(withLine.image, r: 255, g: 0, b: 0) > count(base.image, r: 255, g: 0, b: 0))

        var grown = plain; grown.wordGrow = true
        let bigger = try #require(CaptionRenderer.shared.render(text, highlight: 1, style: grown, scale: 1, canvas: canvas))
        #expect(count(bigger.image, r: 255, g: 0, b: 0) > count(base.image, r: 255, g: 0, b: 0))
        // The other words stay white, the same size.
        #expect(abs(count(bigger.image, r: 255, g: 255, b: 255) - count(base.image, r: 255, g: 255, b: 255)) < 200)
    }
}
