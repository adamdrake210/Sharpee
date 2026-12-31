import AppKit
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Animation plans (ANIM-005), a project's animation style and style from a picture (ANIM-002):
/// the plan_animations and set_animation_style tools, making a plan, and reading a picture,
/// with the AI stand-in (`AnimationStub`).
/// (Inside AnimationToolTests, so it never runs alongside it: they share the stand-in.)
extension AnimationToolTests {
@MainActor @Suite struct PlanTools {
    /// `goodPage` sized to whatever frame it's made for (side by side is half the width).
    static let page = AnimationToolTests.goodPage
        .replacingOccurrences(of: "width:1920px;height:1080px", with: "width:100vw;height:100vh")
        .replacingOccurrences(of: "translateX(1500px)", with: "translateX(40vw)")

    /// A plan over two stretches of the session's words; the second carries out `marker`.
    private func planAnswer(_ s: EditorSession, marker: MarkerID? = nil) -> String {
        let (i, j) = stretches(s)
        let words = s.planWords
        let a = (words[i.0].start, words[i.1].end), b = (words[j.0].start, words[j.1].end)
        return """
            {"animations": [
              {"start": \(a.0), "end": \(a.1), "placement": "full screen", "request": "A map of Czechia", "stock": "", "marker": ""},
              {"start": \(b.0), "end": \(b.1), "placement": "speaker top", "request": "Three verbs, one by one", "stock": "", "marker": "\(marker?.uuid.uuidString ?? "")"}
            ]}
            """
    }

    /// Two stretches of words, each at least 3 s long (word indices, first and last).
    private func stretches(_ s: EditorSession) -> ((Int, Int), (Int, Int)) {
        let words = s.planWords
        func stretch(from: Int) -> (Int, Int) {
            let end = words.indices.first { $0 > from && words[$0].end - words[from].start >= 3 } ?? words.count - 1
            return (from, end)
        }
        let first = stretch(from: 0)
        return (first, stretch(from: first.1 + 2))
    }

    /// A word inside the second stretch (where the marker goes).
    private func markerWord(_ s: EditorSession) -> AnimationPlan.TimedWord {
        let j = stretches(s).1
        return s.planWords[(j.0 + j.1) / 2]
    }

    @Test func aPlanIsSuggestedAndShownForTheUserToCheck() async throws {
        let s = sampleSession()
        s.animationEndpoint = AnimationToolTests.endpoint
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let marker = Marker(at: s.resolved.anchor(at: markerWord(s).start), note: "full: three verbs")
        s.perform(.addMarker(s.videoID, marker), label: "Add marker")
        AnimationStub.reset(pages: [], answers: [planAnswer(s, marker: marker.id)])

        let result = try await callToolForObject(s, "plan_animations", ["guidance": "mostly full screen"])
        #expect(result["shown_to_user"] as? Bool == true)
        let rows = try #require(result["animations"] as? [[String: Any]])
        #expect(rows.count == 2)
        // In a landscape video, stacked becomes side by side.
        #expect(rows[1]["placement"] as? String == "speaker left")
        #expect(rows[1]["from_marker"] as? Bool == true)
        #expect(s.animationPlanShown)
        let plan = try #require(s.animationPlan)
        #expect(plan.guidance == "mostly full screen")
        let (i, _) = stretches(s)
        #expect(plan.entries[0].from == s.planWords[i.0].id && plan.entries[0].to == s.planWords[i.1].id)
        #expect(!plan.entries[0].quote.isEmpty)
        // What the AI was asked: the transcript, the marker, what the user wants; the main model.
        let request = try #require(AnimationStub.requests.last)
        #expect(request["model"] as? String == AssistantClient.model)
        #expect((request["system"] as? String)?.contains("You plan animations") == true)
        let user = AnimationStub.userText(request)
        #expect(user.contains("What I want: mostly full screen"))
        #expect(user.contains("full: three verbs") && user.contains(marker.id.uuid.uuidString))
        #expect(user.contains(s.planWords[0].text))
        // Nothing was made or changed (only the marker added before).
        #expect(!s.video.layers.contains { $0.name == EditorSession.animationLayerName })
    }

    @Test func aPlanIsMadeSeveralAtATimeAndItsMarkerIsDone() async throws {
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = AnimationToolTests.endpoint
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let marker = Marker(at: s.resolved.anchor(at: markerWord(s).start), note: "full: three verbs")
        s.perform(.addMarker(s.videoID, marker), label: "Add marker")
        AnimationStub.reset(pages: [Self.page, Self.page, Self.page],
                            answers: [planAnswer(s, marker: marker.id)])
        let plan = try await s.askForAnimationPlan(guidance: "")
        try #require(plan.entries.count == 2)
        var draft = AnimationPlanDraft()
        draft.entries = plan.entries
        // A third row the user unticked isn't made.
        var skipped = plan.entries[0]
        skipped.id = UUID(); skipped.include = false
        draft.entries.append(skipped)
        s.animationPlan = draft

        let job = try #require(s.makePlannedAnimations())
        await job.value
        #expect(s.lastError == nil)
        #expect(s.animationPlan == nil)
        let made = s.video.layers.filter { $0.name == EditorSession.animationLayerName }.flatMap(\.items)
        #expect(made.count == 2)
        #expect(Set(made.compactMap { $0.animation?.placement }) == [.fullScreen, .speakerLeft])
        // In the project's style, and the marker it came from is done.
        #expect(made.allSatisfy { $0.animation?.style == s.animationStyle.name })
        #expect(s.video.marker(marker.id)?.status == .done)
        // Each is its own undo step: one undo takes one away.
        s.undo()
        #expect(s.video.layers.filter { $0.name == EditorSession.animationLayerName }.flatMap(\.items).count == 1)
    }

    @Test func aPlanRowWhoseWordsWereCutIsReportedNotMade() async throws {
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = AnimationToolTests.endpoint
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        AnimationStub.reset(pages: [Self.page], answers: [planAnswer(s)])
        let plan = try await s.askForAnimationPlan(guidance: "")
        try #require(plan.entries.count == 2)
        s.animationPlan = AnimationPlanDraft(entries: plan.entries)
        // The first row's words are cut after planning.
        let first = try #require(plan.entries[0].from), last = try #require(plan.entries[0].to)
        s.perform(.deleteWords(s.videoID, from: first, through: last), label: "Cut")
        await s.makePlannedAnimations()?.value
        #expect(s.video.layers.filter { $0.name == EditorSession.animationLayerName }.flatMap(\.items).count == 1)
        #expect(s.lastError?.contains("1 of the 2") == true)
        #expect(s.lastError?.contains("cut") == true)
    }

    @Test func aProjectHasItsOwnAnimationStyle() async throws {
        let store = AnimationStyleStore.shared
        let czech = AnimationStyle(name: "Czech learner", colours: ["#D7141A", "#11457E", "#FFFFFF"], font: "Avenir Next")
        try store.save(czech)
        defer { store.delete(czech) }
        let s = sampleSession()
        #expect(s.animationStyle.name == store.defaultStyle.name)

        #expect(await refusal(s, "set_animation_style", ["style": "Nope"])?.contains("No animation style") == true)
        let set = try await callToolForObject(s, "set_animation_style", ["style": "czech"])
        #expect(set["animation_style"] as? String == "Czech learner")
        #expect(s.project.animationStyle == "Czech learner")
        #expect(s.animationStyle == czech)
        let overview = try await callToolForObject(s, "get_overview")
        #expect(overview["animation_style"] as? String == "Czech learner")
        #expect((overview["animation_styles"] as? [String])?.contains("Czech learner") == true)
        // Undo, and back to the default (the agent's edits in a row are one undo step).
        s.undo()
        #expect(s.project.animationStyle == nil)
        s.setProjectAnimationStyle("Czech learner")
        _ = try await callToolForObject(s, "set_animation_style", ["style": ""])
        #expect(s.project.animationStyle == nil)
        // A style that's gone falls back to the default.
        store.delete(czech)
        #expect(s.animationStyle.name == store.defaultStyle.name)
    }

    @Test func aStyleIsSuggestedFromAPicture() async throws {
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        AnimationStub.reset(pages: [], answers: [
            ##"{"name": "Czech learner", "colours": ["#d7141a", "#11457e", "#ffffff"], "font": "Avenir Next", "background": "#11457E", "motion": "playful", "notes": "Rounded cards."}"##,
        ])
        // A big red and blue picture (it's sent smaller).
        let image = NSImage(size: NSSize(width: 3000, height: 2000), flipped: false) { rect in
            NSColor(hex: "#D7141A").setFill(); rect.fill()
            NSColor(hex: "#11457E").setFill(); NSRect(x: 0, y: 0, width: 3000, height: 1000).fill()
            return true
        }
        let (style, cost) = try await StylePictureReader(apiKey: "test", endpoint: AnimationToolTests.endpoint)
            .read(image, fonts: ["Avenir Next", "Georgia"])
        #expect(style.name == "Czech learner")
        #expect(style.colours == ["#D7141A", "#11457E", "#FFFFFF"])
        #expect(style.background == "#11457E" && style.motion == .playful)
        #expect(cost > 0)
        // The picture went as an image block, at most 1,500 pixels wide.
        let request = try #require(AnimationStub.requests.last)
        let content = try #require((request["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        let source = try #require(content.first?["source"] as? [String: Any])
        #expect(source["media_type"] as? String == "image/png")
        let png = try #require((source["data"] as? String).flatMap { Data(base64Encoded: $0) })
        #expect(NSBitmapImageRep(data: png)?.pixelsWide == 1500)
        #expect((content.last?["text"] as? String)?.contains("Georgia") == true)
    }
}
}
