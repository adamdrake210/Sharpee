import Foundation
import Testing
@testable import EditorCore

/// Regression (2026-12-23): two camera takes on a layer both hung from one 0.04 s word, the
/// last bit of another recording left in the video. Cutting that sliver collapsed both takes
/// to nothing (their word was gone and no other word of that recording was left, so they went
/// to 0:00).
@MainActor @Suite struct KeepItemsInPlaceTests {
    /// Scene A 0–10 s, a 0.04 s sliver of B (with one word) at 10, scene A again 10.04–40.04,
    /// and two camera takes hanging from B's word: 10.03–25.01 and 25.01–30.01.
    private func project() -> (Project, VideoID, [ItemID]) {
        var p = Project(name: "Sliver")
        let a = SourceMedia(name: "a.mov", location: .referenced(path: "/a.mov", bookmark: nil),
                            kind: .camera, duration: 40, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let b = SourceMedia(name: "b.mov", location: .referenced(path: "/b.mov", bookmark: nil),
                            kind: .screen, duration: 30, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let take = SourceMedia(name: "Take 30", location: .recorded(relativePath: "recordings/Take 30.mov"),
                               kind: .camera, duration: 60, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let aWords = (0..<20).map { Word(text: "a\($0)", range: TimeRange(Double($0) + 0.2, Double($0) + 0.8), language: .en) }
        let sliverWord = Word(text: "vytvořil", range: TimeRange(22.14, 22.16), language: .cs)
        p.sources = [a, b, take]
        p.transcripts = [Transcript(source: a.id, words: aWords), Transcript(source: b.id, words: [sliverWord])]
        var v = Video(name: "Main")
        v.spine = [Segment(source: a.id, range: TimeRange(0, 10)),
                   Segment(source: b.id, range: TimeRange(22.13, 22.17)),
                   Segment(source: a.id, range: TimeRange(10, 40))]
        let hang = { (offset: Double) in Anchor.word(sliverWord.id, edge: .start, offset: offset) }
        let first = Item(start: hang(0.02), end: hang(15), content: .media(take.id, speechLocked: false))
        let second = Item(start: hang(15), end: hang(20), content: .media(take.id, speechLocked: false))
        v.layers = [Layer(name: "Recordings", kind: .video, items: [first, second])]
        p.videos = [v]
        return (p, v.id, [first.id, second.id])
    }

    @Test func cuttingTheSliverLeavesTheTakesInPlace() throws {
        let (p, vid, ids) = project()
        let editor = Editor(project: p)
        var r = ResolvedVideo(project: editor.project, video: editor.project.videos[0])
        #expect(abs(r.itemTimes[ids[0]]!.start - 10.03) < 0.001)
        try editor.apply(.deleteRange(vid, TimeRange(10, 10.04)), label: "Delete")
        r = ResolvedVideo(project: editor.project, video: editor.project.videos[0])
        #expect(abs(r.duration - 40) < 0.001)
        let first = try #require(r.itemTimes[ids[0]]), second = try #require(r.itemTimes[ids[1]])
        // The start was in the sliver: it goes to the cut. Everything later moves 0.04 s earlier.
        #expect(abs(first.start - 10) < 0.01)
        #expect(abs(first.end - 24.97) < 0.01)
        #expect(abs(second.start - 24.97) < 0.01 && abs(second.end - 29.97) < 0.01)
        // One undo step puts it all back.
        editor.undo()
        #expect(editor.project.videos == p.videos)
    }

    @Test func aTitleOnCutWordsStillMovesToTheNextWord() throws {
        // Wholly inside the cut: as before (design doc §3.3), it follows the next word.
        var (p, vid, _) = project()
        let w = p.transcripts[0].words[3]
        let title = Item(start: .word(w.id, edge: .start, offset: 0), end: .word(w.id, edge: .end, offset: 0),
                         content: .title(text: "Hi", style: "Clean lower · white"))
        p.videos[0].layers.append(Layer(name: "Titles", kind: .title, items: [title]))
        let editor = Editor(project: p)
        try editor.apply(.deleteRange(vid, TimeRange(3, 4)), label: "Delete")
        let item = editor.project.videos[0].layers.last!.items[0]
        #expect(item == title)
    }
}
