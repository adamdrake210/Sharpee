import Foundation
import Testing
@testable import EditorCore

/// A project the size of a real 30-minute talk: one recording with 5,000 words, 300 cuts,
/// captions over the whole video and 50 titles anchored to words. Small test projects don't
/// show slow code; this one does.
func makeLongProject() -> (Project, VideoID) {
    var p = Project(name: "Long")
    let src = SourceMedia(name: "talk.mov", location: .referenced(path: "/talk.mov", bookmark: nil),
                          kind: .camera, duration: 2400, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    // Words 0.3 s long, 0.06 s apart, with a 1 s pause after every 10th word.
    var words: [Word] = [], pauses: [TimeRange] = []
    var t = 0.0
    for i in 0..<5000 {
        words.append(Word(text: "w\(i)", range: TimeRange(t, t + 0.3), language: i % 7 == 0 ? .cs : .en,
                          sentenceEnd: i % 10 == 9, paragraphStart: i % 50 == 0))
        t += 0.36
        if i % 10 == 9 { pauses.append(TimeRange(t - 0.06, t + 1)); t += 1 }
    }
    p.sources = [src]
    p.transcripts = [Transcript(source: src.id, words: words, pauses: pauses)]

    // 300 cuts: every ~16 words, the next word is cut out.
    var v = Video(name: "Long-form")
    var start = 0.0
    for i in stride(from: 16, to: 4800, by: 16) {
        v.spine.append(Segment(source: src.id, range: TimeRange(start, words[i].range.start)))
        start = words[i + 1].range.start
    }
    v.spine.append(Segment(source: src.id, range: TimeRange(start, src.duration)))

    let captions = Item(start: .word(words[0].id, edge: .start, offset: 0),
                        end: .word(words[4999].id, edge: .end, offset: 0), content: .captions(Captions()))
    let titles = stride(from: 16, to: 4800, by: 96).map { i in      // some on cut words
        Item(start: .word(words[i].id, edge: .start, offset: 0), end: .word(words[i + 5].id, edge: .end, offset: 0),
             content: .title(text: "T\(i)", style: "default"))
    }
    v.layers = [Layer(name: "Captions", kind: .caption, items: [captions]),
                Layer(name: "Title", kind: .title, items: titles)]
    p.videos = [v]
    return (p, v.id)
}

/// Seconds `body` takes (the fastest of `runs`, to skip one-off hiccups).
func seconds(runs: Int = 3, _ body: () throws -> Void) rethrows -> Double {
    var best = Double.infinity
    for _ in 0..<runs {
        let start = Date()
        try body()
        best = min(best, Date().timeIntervalSince(start))
    }
    return best
}

/// Time budgets for the work done after every edit on a long video. They're generous (tests
/// run unoptimised, and on a busy machine), so they only catch something becoming many times
/// slower, e.g. a loop over every word inside a loop over every cut.
@Suite struct SpeedTests {
    @Test func theLongProjectLooksRight() {
        let (p, _) = makeLongProject()
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(p.videos[0].spine.count == 300)
        #expect(r.keptWords.count == 5000 - 299)     // one word cut at each join
        #expect(r.duration > 1500)
    }

    @Test func resolvingIsQuick() {
        let (p, _) = makeLongProject()
        let time = seconds { _ = ResolvedVideo(project: p, video: p.videos[0]) }
        print("resolve: \(Int(time * 1000)) ms")
        #expect(time < 0.1)       // was ~190 ms (debug build) before word lookups used binary search
    }

    @Test func theTranscriptAndPausesAreQuick() {
        let (p, _) = makeLongProject()
        let v = p.videos[0]
        let tokens = seconds { _ = Script.tokens(project: p, video: v) }
        let pauses = seconds { _ = Pauses.find(project: p, video: v) }
        let subtitles = seconds { _ = Subtitles.cues(project: p, video: v) }
        print("tokens: \(Int(tokens * 1000)) ms, pauses: \(Int(pauses * 1000)) ms, subtitles: \(Int(subtitles * 1000)) ms")
        // Were 540 / 240 / 810 ms.
        #expect(tokens < 0.15)
        #expect(pauses < 0.15)
        #expect(subtitles < 0.15)
    }

    @Test func captionsAreQuick() throws {
        let (p, _) = makeLongProject()
        let v = p.videos[0]
        let r = ResolvedVideo(project: p, video: v)
        let item = v.layers[0].items[0]
        guard case .captions(let c) = item.content else { Issue.record("not captions"); return }
        let time = seconds { _ = CaptionCues.cues(item: item, captions: c, resolved: r, project: p) }
        print("caption cues: \(Int(time * 1000)) ms")
        #expect(time < 0.15)      // was ~650 ms
    }

    @Test func tighteningEveryGapIsQuick() throws {
        let (p, vid) = makeLongProject()
        var copy = p
        let time = try seconds(runs: 1) { try copy.apply(.tightenGaps(vid, longerThan: 0.5, to: 0.3)) }
        print("tighten gaps: \(Int(time * 1000)) ms, \(copy.videos[0].spine.count) pieces")
        #expect(time < 0.5)       // was 158 seconds: it re-resolved the whole video after each of the 480 cuts
    }

    /// Cutting several stretches in one pass gives the same pieces as cutting them one by one.
    @Test func severalCutsInOnePassMatchOneByOne() {
        let (p, _, _) = makeSimpleProject()
        var video = p.videos[0]
        // A second scene from 7.5 s, so a scene start gets cut too.
        video.spine = [Segment(source: video.spine[0].source, range: TimeRange(0, 7.5)),
                       Segment(source: video.spine[0].source, range: TimeRange(7.5, 15))]
        video.spine[1].startsScene = true
        let cuts = [TimeRange(0, 1), TimeRange(3, 4), TimeRange(5, 6), TimeRange(7.5, 9), TimeRange(14, 15)]

        var onePass = video
        Spine.removeTimeline(cuts, from: &onePass, resolved: ResolvedVideo(project: p, video: video))
        var oneByOne = video
        for cut in cuts.reversed() {
            Spine.removeTimeline(cut, from: &oneByOne, resolved: ResolvedVideo(project: p, video: oneByOne))
        }
        func shape(_ v: Video) -> [String] { v.spine.map { "\($0.range) \($0.startsScene)" } }
        #expect(shape(onePass) == shape(oneByOne))
        #expect(onePass.spine.count == 4)       // 1–3, 4–5, 6–7.5, 9–14
        #expect(onePass.spine.contains { $0.startsScene })    // the second scene survives its first second being cut
    }
}
