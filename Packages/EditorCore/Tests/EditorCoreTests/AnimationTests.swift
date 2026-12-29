import Foundation
import Testing
@testable import EditorCore

@Suite struct AnimationTests {
    @Test func aStyleFileRoundTrips() {
        let style = AnimationStyle(name: "Bold", colours: ["#000000", "#39FF14"], font: "Avenir Next",
                                   background: nil, motion: .playful, notes: "Thick lines.\nNo emoji.")
        let back = AnimationStyle.parse(style.markdown, fileName: "whatever")
        #expect(back == style)
        #expect(style.fileName == "Bold.md")
    }

    @Test func aStyleFileForgivesItsWriter() {
        let text = """
        ---
        colors: 2ecc40, #111, nonsense, #ffffff
        background: transparent
        motion: Calm
        ---
        Hand drawn.
        """
        let style = AnimationStyle.parse(text, fileName: "Mine")
        #expect(style.name == "Mine")
        #expect(style.colours == ["#2ECC40", "#FFFFFF"])
        #expect(style.background == nil)
        #expect(style.motion == .calm)
        #expect(style.font == AnimationStyle.clean.font)
        #expect(style.notes == "Hand drawn.")
    }

    @Test func theBriefCarriesSizeTimingStyleAndWords() {
        var brief = AnimationBrief(request: "bar chart: 2%, 15%, 60%", style: .clean, placement: .over,
                                   width: 1920, height: 1080, duration: 6.5,
                                   words: [.init(text: "two", time: 0.4), .init(text: "sixty", time: 4.25)],
                                   images: ["../media/logo512.png"])
        #expect(brief.system.contains("1920×1080"))
        #expect(brief.system.contains("6.50 seconds"))
        #expect(brief.system.contains("transparent"))
        #expect(brief.system.contains("#2ECC40"))
        #expect(brief.user.contains("Make an animation of: bar chart"))
        #expect(brief.user.contains("4.25 sixty"))
        #expect(brief.user.contains("../media/logo512.png"))
        brief.placement = .fullScreen
        #expect(brief.system.contains("WHOLE frame"))
        #expect(brief.system.contains("#111111"))
    }

    @Test func aChangeSendsThePageAndTheNote() {
        let brief = AnimationBrief(request: "three steps", style: .clean, placement: .fullScreen, width: 1080, height: 1920,
                                   duration: 8, words: [], previousPage: "<html>old</html>", change: "make the arrows thicker")
        #expect(brief.user.contains("make the arrows thicker"))
        #expect(brief.user.contains("<html>old</html>"))
        #expect(!brief.user.contains("Make an animation of"))
    }

    @Test func aRetryListsWhatWasWrong() {
        var brief = AnimationBrief(request: "a map", style: .clean, placement: .over, width: 1920, height: 1080,
                                   duration: 5, words: [], previousPage: "<html>bad</html>")
        brief.problems = ["It uses the real clock."]
        #expect(brief.user.contains("It uses the real clock."))
        #expect(brief.user.contains("<html>bad</html>"))
    }

    @Test func theAnswerIsRead() {
        let answer = #"{"name":"Three steps","html":"<!DOCTYPE html><html></html>"}"#
        #expect(AnimationBrief.parse(answer)?.name == "Three steps")
        #expect(AnimationBrief.parse(#"{"name":"","html":"<html></html>"}"#)?.name == "Animation")
        #expect(AnimationBrief.parse("not json") == nil)
        #expect(AnimationBrief.parse(#"{"name":"x","html":"  "}"#) == nil)
    }

    @Test func pagesThatBreakTheRulesAreCaught() {
        let good = #"<!DOCTYPE html><html><body><div style="animation: a 1s forwards"></div><img src="../media/a.png"></body></html>"#
        #expect(AnimationBrief.problems(in: good).isEmpty)
        #expect(AnimationBrief.problems(in: "just text").count == 1)
        #expect(!AnimationBrief.problems(in: #"<html><script src="https://cdn.x/gsap.js"></script></html>"#).isEmpty)
        #expect(!AnimationBrief.problems(in: #"<html><style>@import url(fonts.googleapis.com)</style></html>"#).isEmpty)
        #expect(!AnimationBrief.problems(in: #"<html><style>b{background:url('//x.com/a.png')}</style></html>"#).isEmpty)
        #expect(!AnimationBrief.problems(in: "<html><script>requestAnimationFrame(f)</script></html>").isEmpty)
        #expect(!AnimationBrief.problems(in: "<html><video src=a.mp4></video></html>").isEmpty)
    }

    @Test func placementsAreNamedLoosely() {
        #expect(AnimationPlacement(key: "Full screen") == .fullScreen)
        #expect(AnimationPlacement(key: "over") == .over)
        #expect(AnimationPlacement(key: "sideways") == nil)
    }

    @Test func theCostIsEstimatedFromThePriceThenFromHistory() {
        let fromPrice = AnimationCost.estimate(price: (4, 20))
        #expect(abs(fromPrice.low - 0.172) < 0.001)
        #expect(abs(fromPrice.high - 0.424) < 0.001)
        let fromHistory = AnimationCost.estimate(price: (4, 20), earlier: [0.2, 0.2, 0.2, 0])
        #expect(abs(fromHistory.low - 0.15) < 0.001)
        #expect(AnimationCost.text((0.1, 0.2), count: 3) == "about $0.30–0.60")
    }

    @Test func anItemKeepsItsAnimationThroughSaving() throws {
        var item = Item(start: .absolute(1), end: .absolute(4), content: .media(SourceID(), speechLocked: false))
        item.animation = AnimationInfo(request: "a map", style: "Clean", placement: .fullScreen, page: "animations/Map.html", cost: 0.2)
        let back = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(back.animation == item.animation)
        // Older items (no animation) still read.
        var plain = item; plain.animation = nil
        #expect(try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(plain)).animation == nil)
    }
}
