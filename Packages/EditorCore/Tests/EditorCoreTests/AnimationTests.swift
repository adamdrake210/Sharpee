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
        #expect(AnimationPlacement(key: "Full screen + headshot") == .headshot)
        #expect(AnimationPlacement(key: "side by side, speaker right") == .speakerRight)
        for p in AnimationPlacement.allCases { #expect(AnimationPlacement(key: p.key) == p) }
    }

    @Test func sideBySideUsesHalfTheFrameAndCoversItWhileGliding() {
        let landscape = Canvas.landscape
        #expect(AnimationPlacement.speakerLeft.pageSize(canvas: landscape) == (960, 1080))
        #expect(AnimationPlacement.headshot.pageSize(canvas: landscape) == (1920, 1080))
        #expect(AnimationPlacement.speakerLeft.transform == Transform(x: 0.5, y: 0, scale: 0.5))
        #expect(AnimationPlacement.speakerRight.transform == Transform(x: 0, y: 0, scale: 0.5))
        #expect(!AnimationPlacement.speakerLeft.fits(.portrait))
        #expect(AnimationPlacement.headshot.fits(.portrait))
        for placement in [AnimationPlacement.speakerLeft, .speakerRight, .speakerTop, .speakerBottom] {
            for p in stride(from: 0.0, through: 1, by: 0.1) {
                let s = placement.split(progress: p)
                // Speaker box and animation (half the frame) leave no gap and nothing outside.
                let first = min(s.speakerStart, s.animationStart), last = max(s.speakerStart + s.speakerLength, s.animationStart + 0.5)
                #expect(first <= 1e-9 && last >= 1 - 1e-9)
                let speakerFirst = placement == .speakerLeft || placement == .speakerTop
                #expect(abs(speakerFirst ? s.animationStart - s.speakerLength : s.speakerStart - (s.animationStart + 0.5)) < 1e-9)
            }
        }
        #expect(AnimationPlacement.speakerLeft.split(progress: 1) == (0, 0.5, 0.5))
        #expect(AnimationPlacement.speakerRight.split(progress: 1) == (0.5, 0.5, 0))
    }

    @Test func aShortStacksWhatALandscapeVideoPutsSideBySide() {
        #expect(AnimationPlacement.speakerTop.pageSize(canvas: .portrait) == (1080, 960))
        #expect(AnimationPlacement.speakerTop.transform == Transform(x: 0, y: 0.5, scale: 1))
        #expect(AnimationPlacement.speakerBottom.transform == Transform(x: 0, y: 0, scale: 1))
        #expect(AnimationPlacement.speakerTop.fits(.portrait) && !AnimationPlacement.speakerTop.fits(.landscape))
        #expect(AnimationPlacement.speakerLeft.fitted(to: .portrait) == .speakerTop)
        #expect(AnimationPlacement.speakerRight.fitted(to: .portrait) == .speakerBottom)
        #expect(AnimationPlacement.speakerBottom.fitted(to: .landscape) == .speakerRight)
        #expect(AnimationPlacement.headshot.fitted(to: .portrait) == .headshot)
        #expect(AnimationPlacement.speakerLeft.fitted(to: .landscape) == .speakerLeft)
        #expect(AnimationPlacement(key: "stacked, speaker on top") == .speakerTop)
        let brief = AnimationBrief(request: "a map", style: .clean, placement: .speakerTop, width: 1080, height: 960, duration: 5, words: [])
        #expect(brief.system.contains("bottom half of the frame, below the speaker"))
    }

    @Test func versionsTakeDifferentApproachesAndTheShownOneIsKnown() {
        var brief = AnimationBrief(request: "a map", style: .clean, placement: .over, width: 1920, height: 1080, duration: 5, words: [])
        #expect(!brief.user.contains("version"))
        brief.version = (2, 3)
        #expect(brief.user.contains("version 2 of 3") && brief.user.contains("different approach"))
        let a = SourceID(), b = SourceID()
        var info = AnimationInfo(request: "a map", style: "Clean", placement: .over, page: "animations/B.html",
                                 versions: [.init(page: "animations/A.html", source: a, name: "A"),
                                            .init(page: "animations/B.html", source: b, name: "B")])
        #expect(info.currentVersion == 1)
        info.versions = nil
        #expect(info.currentVersion == nil)
        // Older files (no versions) still read.
        let old = #"{"request":"a","style":"Clean","placement":"over","page":"p.html","cost":0}"#
        #expect(try! JSONDecoder().decode(AnimationInfo.self, from: Data(old.utf8)).versions == nil)
    }

    @Test func stockPicturesAreListedForTheAI() {
        var brief = AnimationBrief(request: "Prague at night", style: .clean, placement: .fullScreen, width: 1920, height: 1080, duration: 5, words: [])
        #expect(!brief.user.contains("Stock photos"))
        brief.stock = [StockPicture(path: "stock/pixabay-1.jpg", tags: "castle, prague, night", width: 1280, height: 853)]
        #expect(brief.user.contains("- stock/pixabay-1.jpg: castle, prague, night (1280×853)"))
    }

    @Test func theLayoutGlidesInAndOut() {
        #expect(AnimationPlacement.progress(at: 0, duration: 6) == 0)
        #expect(AnimationPlacement.progress(at: 0.2, duration: 6) == 0.5)
        #expect(AnimationPlacement.progress(at: 3, duration: 6) == 1)
        #expect(AnimationPlacement.progress(at: 6, duration: 6) == 0)
        // A 1 s animation glides for a quarter second each way.
        #expect(AnimationPlacement.progress(at: 0.25, duration: 1) == 1)
    }

    @Test func theHeadshotSitsInTheCornerAndTheAIIsToldToKeepItClear() {
        let box = AnimationPlacement.headshotBox(canvas: .landscape)
        #expect(box.size == 432 && box.x == 1920 - 54 - 432 && box.y == 1080 - 54 - 432)
        let source = AnimationPlacement.headshotSource(canvas: .landscape)
        #expect(source.size == 810 && source.x == 555 && source.y >= 0)
        let brief = AnimationBrief(request: "a map", style: .clean, placement: .headshot, width: 1920, height: 1080, duration: 5, words: [])
        #expect(brief.system.contains("circle 432 px"))
        let side = AnimationBrief(request: "a map", style: .clean, placement: .speakerLeft, width: 960, height: 1080, duration: 5, words: [])
        #expect(side.system.contains("right half") && side.system.contains("960×1080"))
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
