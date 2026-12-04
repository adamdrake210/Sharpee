import Foundation
import Testing
@testable import EditorCore

extension Fragment.Paste {
    var tuple: ([EditOperation], [ItemID]) { (ops, items) }
}

@Suite struct FragmentTests {
    /// A title at 3–6 s and a sound at 3–4 s on their own layers (words start every 1.5 s).
    func titleAndBoom() throws -> (Project, VideoID, Item, Item, SourceMedia) {
        var (p, vid, _) = makeSimpleProject()
        let boom = SourceMedia(name: "boom.wav", location: .referenced(path: "/lib/boom.wav", bookmark: nil),
                               kind: .audio, duration: 1, fps: 0, pixelWidth: 0, pixelHeight: 0)
        let titles = Layer(name: "Titles", kind: .title), sounds = Layer(name: "Sounds", kind: .sound)
        let title = Item(start: .absolute(3), end: .absolute(6), content: .title(text: "Hi", style: "Bold"))
        var sound = Item(start: .absolute(3), end: .absolute(4), content: .media(boom.id, speechLocked: false))
        sound.volume = 0.5
        try p.apply(.addSource(boom))
        try p.apply(.addLayer(vid, titles)); try p.apply(.addLayer(vid, sounds))
        try p.apply(.insertItem(vid, titles.id, title)); try p.apply(.insertItem(vid, sounds.id, sound))
        return (p, vid, title, sound, boom)
    }

    func times(_ p: Project, _ ids: [ItemID]) -> [TimeRange] {
        let r = ResolvedVideo(project: p, video: p.videos[0])
        return ids.compactMap { r.itemTimes[$0] }
    }

    @Test func pasteKeepsTheTimingBetweenItems() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [sound.id, title.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        #expect(fragment.parts.map(\.layerName) == ["Titles", "Sounds"])      // back to front
        #expect(fragment.length == 3)

        // Pasted twice (QUICK-007): both land on the layers they came from, which have room.
        for at in [8.0, 12.0] {
            let (ops, ids) = fragment.pasteOperations(into: p, video: vid, at: at).tuple
            for op in ops { try p.apply(op) }
            #expect(times(p, ids).map { ($0.start * 1000).rounded() / 1000 } == [at, at])
            #expect(times(p, ids).map(\.duration).map { ($0 * 1000).rounded() / 1000 } == [3, 1])
        }
        #expect(p.videos[0].layers.count == 2)
        #expect(p.videos[0].layers.map(\.items.count) == [3, 3])
        #expect(p.sources.count == 2)                                         // the sound wasn't added again
        // The copy keeps the item's settings, with a new id, attached to the word spoken there.
        let pasted = try #require(p.videos[0].layers[1].items.last)
        #expect(pasted.volume == 0.5 && pasted.id != sound.id)
        if case .word = pasted.start {} else { Issue.record("not attached to a word") }
    }

    @Test func overlappingPasteGoesOnANewLayer() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let (ops, _) = fragment.pasteOperations(into: p, video: vid, at: 3.5).tuple   // overlaps both
        for op in ops { try p.apply(op) }
        #expect(p.videos[0].layers.map(\.kind) == [.title, .sound, .title, .sound])
    }

    @Test func fittingToASelectionStretchesTitlesOnly() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let (ops, ids) = fragment.pasteOperations(into: p, video: vid, at: 0, fitting: TimeRange(7.5, 13.5)).tuple
        for op in ops { try p.apply(op) }
        let t = times(p, ids)
        #expect(t[0] == TimeRange(7.5, 13.5))          // the title covers the selection
        #expect(t[1].start == 7.5 && abs(t[1].duration - 1) < 1e-9)   // the sound keeps its length
    }

    @Test func pastingIntoAnotherProjectAddsTheFile() throws {
        let (p, _, title, sound, boom) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        var (other, vid, _) = makeSimpleProject()
        let (ops, ids) = fragment.pasteOperations(into: other, video: vid, at: 1.5, group: GroupID(), comboName: "Boom").tuple
        for op in ops { try other.apply(op) }
        #expect(other.source(boom.id)?.name == "boom.wav")
        #expect(times(other, ids).count == 2)
        let items = other.videos[0].layers.flatMap(\.items)
        #expect(Set(items.compactMap(\.groupID)).count == 1 && items.allSatisfy { $0.comboName == "Boom" })
    }

    @Test func captionsAreNotCopied() throws {
        let (p, _, _, _, _) = try titleAndBoom()
        var q = p
        let layer = Layer(name: "Captions", kind: .caption)
        let caption = Item(start: .absolute(0), end: .absolute(5), content: .captions(Captions()))
        try q.apply(.addLayer(q.videos[0].id, layer)); try q.apply(.insertItem(q.videos[0].id, layer.id, caption))
        #expect(Fragment(items: [caption.id], resolved: ResolvedVideo(project: q, video: q.videos[0]), project: q) == nil)
    }
}

@Suite struct ComboTests {
    @Test func searchFindsWordsAndPutsRecentFirst() throws {
        let empty = Fragment(parts: [])
        var a = Combo(name: "Title + quiet boom", fragment: empty)
        var b = Combo(name: "Lower third + whoosh", fragment: empty)
        let c = Combo(name: "Chapter card", fragment: empty)
        a.created = Date(timeIntervalSince1970: 100); b.created = Date(timeIntervalSince1970: 200)
        #expect(Combo.search([a, b], for: "").map(\.name) == ["Lower third + whoosh", "Title + quiet boom"])
        a.lastUsed = Date(timeIntervalSince1970: 300)                 // used since: first now
        #expect(Combo.search([a, b], for: "").map(\.name) == ["Title + quiet boom", "Lower third + whoosh"])
        #expect(Combo.search([a, b, c], for: "BOOM title").map(\.name) == ["Title + quiet boom"])
        #expect(Combo.search([a, b, c], for: "zzz").isEmpty)
    }

    @Test func comboSummaryAndSaving() throws {
        let (p, _, title, sound, _) = try FragmentTests().titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let combo = Combo(name: "Title + boom", fragment: fragment)
        #expect(combo.summary == "Sound + title")       // front layer first (sounds were added last)
        let back = try JSONDecoder().decode(Combo.self, from: JSONEncoder().encode(combo))
        #expect(back == combo)
    }
}

@Suite struct SceneFragmentTests {
    /// Scenes 0–6 s and 6–15 s (with a crossfade into the second), and music over the first.
    func introWithMusic() throws -> (Project, VideoID, Item) {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, Transition(kind: .crossfade, duration: 0.8)))
        try p.apply(.setSceneVolume(vid, p.videos[0].spine[0].id, 0.5))
        let song = SourceMedia(name: "song.m4a", location: .referenced(path: "/lib/song.m4a", bookmark: nil),
                               kind: .audio, duration: 60, fps: 0, pixelWidth: 0, pixelHeight: 0)
        let music = Layer(name: "Music", kind: .music)
        let item = Item(start: .absolute(0), end: .absolute(6), content: .media(song.id, speechLocked: false))
        try p.apply(.addSource(song)); try p.apply(.addLayer(vid, music)); try p.apply(.insertItem(vid, music.id, item))
        return (p, vid, item)
    }

    @Test func aSceneIsPastedAtANearbyBoundaryWithItsTransitionsAndMusic() throws {
        var (p, vid, music) = try introWithMusic()
        let fragment = try #require(Fragment(items: [music.id], scenes: [p.videos[0].spine[0].id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        #expect(fragment.scenes.count == 1 && fragment.scenes[0].length == 6)
        #expect(fragment.scenes[0].transitionOut?.kind == .crossfade)

        let paste = fragment.pasteOperations(into: p, video: vid, at: 6.6)    // 0.6 s from the boundary
        for op in paste.ops { try p.apply(op) }
        #expect(paste.start == 6)
        let spine = p.videos[0].spine
        #expect(spine.count == 3)
        #expect(spine[1].id == paste.scenes[0] && spine[1].volume == 0.5 && spine[1].startsScene)
        #expect(spine[2].transition?.kind == .crossfade)                       // the transition out
        #expect(spine[1].isRepeat == true)                                     // the same footage again
        #expect(Set(ResolvedVideo(project: p, video: p.videos[0]).keptWords).count
                == ResolvedVideo(project: p, video: p.videos[0]).keptWords.count)   // each word once
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 21)
        #expect(r.itemTimes[paste.items[0]].map { abs($0.start - 6) < 1e-9 && abs($0.duration - 6) < 1e-9 } == true)
    }

    @Test func farFromABoundaryTheSceneIsSplit() throws {
        var (p, vid, music) = try introWithMusic()
        let fragment = try #require(Fragment(items: [music.id], scenes: [p.videos[0].spine[0].id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let paste = fragment.pasteOperations(into: p, video: vid, at: 10)
        for op in paste.ops { try p.apply(op) }
        #expect(paste.start == 10)
        #expect(p.videos[0].spine.count == 4)                                  // 0–6, 6–10, new, 10–15
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 21)
    }

    @Test func oldCombosWithoutScenesStillLoad() throws {
        let json = #"{"parts":[]}"#
        let f = try JSONDecoder().decode(Fragment.self, from: Data(json.utf8))
        #expect(f.scenes.isEmpty)
    }
}

@MainActor @Suite struct AgentRunTests {
    @Test func anAgentsCallsMergeIntoOneUndoStep() throws {
        let (p, _, words) = makeSimpleProject()
        let editor = Editor(project: p)
        let agent = Origin.agent(name: "Claude Code")
        try editor.apply(.correctWord(words[0].id, text: "user"), label: "Correct")
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "Fix one", origin: agent)
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Fix two", origin: agent)
        try editor.applyAsRun([.correctWord(words[3].id, text: "c")], label: "Fix three", origin: agent)
        #expect(editor.history.map(\.label) == ["Correct", "Fix one + 2 more"])
        editor.undo()                                    // the whole run at once
        #expect(editor.project.word(words[3].id)?.word.text == "w3")
        #expect(editor.project.word(words[1].id)?.word.text == "w1")
        #expect(editor.project.word(words[0].id)?.word.text == "user")
        // A user edit in between starts a new run.
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "Fix one", origin: agent)
        try editor.apply(.correctWord(words[5].id, text: "x"), label: "Correct")
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Fix two", origin: agent)
        #expect(editor.history.map(\.label) == ["Correct", "Fix one", "Correct", "Fix two"])
    }
}

@MainActor @Suite struct KnownRunTests {
    @Test func eachKnownRunIsItsOwnUndoStep() throws {
        let (p, _, words) = makeSimpleProject()
        let editor = Editor(project: p)
        let origin = Origin.assistant(cost: nil)
        let first = UUID(), second = UUID()
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "One", origin: origin, run: first)
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Two", origin: origin, run: first)
        try editor.applyAsRun([.correctWord(words[3].id, text: "c")], label: "Three", origin: origin, run: second)
        #expect(editor.history.map(\.label) == ["One + 1 more", "Three"])
    }
}

@Suite struct SkillTests {
    @Test func skillsSurviveTheirFileAndPlainFilesWork() {
        let skill = Skill(name: "Shorts editing", useWhen: "making a Short", body: "- Hook first\n- Under 60 s")
        let back = Skill.parse(skill.markdown, fileName: "whatever")
        #expect(back == skill)
        #expect(skill.fileName == "Shorts editing.md")
        let plain = Skill.parse("Always zoom 111% on a new topic.", fileName: "Zooms")
        #expect(plain.name == "Zooms" && plain.useWhen.isEmpty && plain.body == "Always zoom 111% on a new topic.")
        #expect(Skill(name: "A/B: test", useWhen: "", body: "").fileName == "A-B- test.md")
    }
}

@Suite struct EndCardTests {
    /// The End Card combo goes on the end of a video as its own scene, with its two titles
    /// over it, and can be inserted again (the background file is added once).
    @Test func theEndCardComboGoesOnTheEnd() throws {
        var (p, vid, _) = makeSimpleProject()
        let card = EndCard()
        let background = SourceMedia(name: "End card background.png", location: .referenced(path: "/cards/background-EA3323.png", bookmark: nil),
                                     kind: .image, duration: 3600, fps: 30, pixelWidth: 1080, pixelHeight: 1920)
        let fragment = card.fragment(background: background, titleAt: Transform(x: 0.2, y: 0.45), subtitleAt: Transform(x: 0.3, y: 0.52))
        for op in fragment.pasteOperations(into: p, video: vid, at: 15, comboName: EndCard.comboName).ops { try p.apply(op) }
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 20)
        #expect(p.videos[0].spine.last?.startsScene == true && p.videos[0].spine.last?.source == background.id)
        let titles = p.videos[0].layers.flatMap(\.items).filter { if case .title = $0.content { true } else { false } }
        #expect(titles.count == 2)
        #expect(titles.allSatisfy { r.itemTimes[$0.id].map { abs($0.start - 15) < 1e-6 && abs($0.end - 20) < 1e-6 } ?? false })
        #expect(titles.compactMap(\.titleLook).map(\.font) == ["Manrope", "Manrope"])
        // Again: the same background file.
        for op in fragment.pasteOperations(into: p, video: vid, at: 20, comboName: EndCard.comboName).ops { try p.apply(op) }
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 25 && p.sources.filter { $0.kind == .image }.count == 1)
    }
}
