import Foundation
import Testing
@testable import EditorCore

@Suite struct AnimationPlanTests {
    /// "w0 … w59", a word every second (0.8 s long), a sentence ending every 10 words.
    private func words(_ n: Int = 60) -> [AnimationPlan.TimedWord] {
        (0..<n).map { (i: Int) -> AnimationPlan.TimedWord in
            let text = i % 10 == 9 ? "w\(i)." : "w\(i)"
            return AnimationPlan.TimedWord(id: WordID(), text: text, start: Double(i), end: Double(i) + 0.8)
        }
    }

    private func brief(vertical: Bool = false, markers: [AnimationPlan.PlanMarker] = []) -> AnimationPlan.Brief {
        AnimationPlan.Brief(words: words(), markers: markers, guidance: "mostly full screen", style: .clean, duration: 60, vertical: vertical)
    }

    @Test func theTranscriptIsReadInShortTimedLines() {
        var list = words(25)
        list[14].start += 2; list[14].end += 2     // a pause before word 14
        let lines = AnimationPlan.lines(list)
        #expect(lines.count == 4)
        #expect(lines[0].text.hasSuffix("w9."))          // a sentence ends a line of 6+ words
        #expect(lines[1].text.hasPrefix("w10") && lines[1].text.hasSuffix("w13"))   // the pause
        #expect(lines[1].end == 13.8)
    }

    @Test func theBriefHasTheTranscriptMarkersAndWhatTheUserWants() {
        let marker = AnimationPlan.PlanMarker(id: MarkerID(), time: 12, note: "full: map of Prague")
        let b = brief(markers: [marker])
        #expect(b.user.contains("What I want: mostly full screen"))
        #expect(b.user.contains(marker.id.uuid.uuidString) && b.user.contains("full: map of Prague"))
        #expect(b.user.contains("[0.0–9.8] w0 w1"))
        #expect(b.system.contains("\"speaker left\"") && !b.system.contains("speaker top"))
        #expect(brief(vertical: true).placements.contains(.speakerTop))
        #expect(!brief(vertical: true).placements.contains(.speakerLeft))
    }

    @Test func theAnswerIsTidiedIntoRowsThatFitTheVideo() throws {
        let marker = AnimationPlan.PlanMarker(id: MarkerID(), time: 12, note: "map")
        let b = brief(markers: [marker])
        let answer = """
        {"animations": [
          {"start": 30, "end": 70, "placement": "full screen", "request": "A timeline", "stock": "", "marker": ""},
          {"start": 10, "end": 15, "placement": "speaker top", "request": "Map of Prague", "stock": "Prague", "marker": "\(marker.id.uuid.uuidString.lowercased())"},
          {"start": 14, "end": 18, "placement": "over", "request": "Overlaps the map", "stock": "", "marker": ""},
          {"start": 40, "end": 41, "placement": "over", "request": "Too short", "stock": "", "marker": ""},
          {"start": 20, "end": 25, "placement": "over", "request": "  ", "stock": "", "marker": ""},
          {"start": 50, "end": 55, "placement": "headshot", "request": "Same marker again", "stock": "", "marker": "\(marker.id.uuid.uuidString)"}
        ]}
        """
        let rows = try #require(AnimationPlan.parse(answer, brief: b))
        #expect(rows.map(\.request) == ["Map of Prague", "A timeline", "Same marker again"])
        #expect(rows[2].marker == nil)                      // a marker is used once
        #expect(rows[0].placement == .speakerLeft)        // stacked becomes side by side in a landscape video
        #expect(rows[0].marker == marker.id && rows[0].stock == "Prague")
        #expect(rows[1].start == 30 && rows[1].end == 50)  // at most 20 s, inside the video
        #expect(AnimationPlan.parse("not json", brief: b) == nil)
    }

    @Test func rowsSnapToTheWordsTheyCover() {
        let list = words()
        var rows = [AnimationPlan.Entry(start: 10.5, end: 14.2, placement: .over, request: "A"),
                    AnimationPlan.Entry(start: 100, end: 104, placement: .over, request: "Past the end")]
        rows = AnimationPlan.snap(rows, to: list)
        #expect(rows.count == 1)
        #expect(rows[0].from == list[10].id && rows[0].to == list[14].id)
        #expect(rows[0].start == 10 && rows[0].end == 14.8)
        #expect(rows[0].quote == "w10 w11 w12 w13 w14")
    }

    @Test func aPlanCostsLittleNextToTheAnimations() {
        let cost = AnimationPlan.cost(of: brief(), price: (4, 20))
        #expect(cost > 0.01 && cost < 0.2)
    }

    @Test func aStyleIsReadFromThePicturesAnswer() throws {
        let fonts = ["Avenir Next", "Georgia", "SF Pro Display"]
        let answer = """
        {"name": "Czech learner", "colours": ["#d7141a", "11457e", "nonsense", "#fff", "#D7141A", "#000000", "#123456"],
         "font": "avenir next", "background": "#11457E", "motion": "playful", "notes": "Rounded cards."}
        """
        let style = try #require(StyleFromPicture.parse(answer, fonts: fonts))
        #expect(style.name == "Czech learner")
        #expect(style.colours == ["#D7141A", "#11457E", "#FFFFFF", "#000000"])
        #expect(style.font == "Avenir Next")
        #expect(style.background == "#11457E")
        #expect(style.motion == .playful)
        #expect(style.notes == "Rounded cards.")

        let odd = try #require(StyleFromPicture.parse(##"{"name": "", "colours": ["#ff0000"], "font": "Comic Neue", "background": "", "motion": "wild", "notes": ""}"##, fonts: fonts))
        #expect(odd.name == "From picture" && odd.colours == AnimationStyle.clean.colours)
        #expect(odd.font == AnimationStyle.clean.font && odd.background == nil && odd.motion == .snappy)
        #expect(StyleFromPicture.user(fonts: fonts, hint: "it's for kids").contains("Georgia"))
    }

    @MainActor @Test func aProjectRemembersItsAnimationStyle() throws {
        let editor = Editor(project: Project(name: "P"))
        try editor.apply(.setAnimationStyle("  Czech learner "), label: "Animation style")
        #expect(editor.project.animationStyle == "Czech learner")
        let data = try JSONEncoder().encode(editor.project)
        #expect(try JSONDecoder().decode(Project.self, from: data).animationStyle == "Czech learner")
        editor.undo()
        #expect(editor.project.animationStyle == nil)
        try editor.apply(.setAnimationStyle("Bold"), label: "x")
        try editor.apply(.setAnimationStyle(""), label: "x")
        #expect(editor.project.animationStyle == nil)
    }
}
