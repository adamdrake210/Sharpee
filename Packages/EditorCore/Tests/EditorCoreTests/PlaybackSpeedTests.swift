import Foundation
import Testing
@testable import EditorCore

/// Speed changes and freeze frames (a stretch played faster or slower; a frame held, silent).
/// The simple project: word i runs from 1.5·i to 1.5·i + 1, the video is 15 s.
@Suite struct PlaybackSpeedTests {
    func times(_ p: Project, _ words: [Word]) -> ResolvedVideo { ResolvedVideo(project: p, video: p.videos[0]) }

    @Test func doubleSpeedHalvesTheStretchAndWordsFollow() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.setSpeed(vid, TimeRange(3, 6), 2))
        let r = times(p, words)
        #expect(abs(r.duration - 13.5) < 1e-9)
        #expect(r.wordTimes[words[2].id] == TimeRange(3, 3.5))
        #expect(r.wordTimes[words[3].id] == TimeRange(3.75, 4.25))
        #expect(r.wordTimes[words[4].id] == TimeRange(4.5, 5.5))
        #expect(p.videos[0].spine.map(\.speed) == [nil, 2, nil])
        #expect(r.segments[1].sourceTime(forTimeline: 4) == 5)

        // Back to normal: one piece again.
        try p.apply(.setSpeed(vid, TimeRange(3, 4.5), nil))
        #expect(p.videos[0].spine.count == 1)
        #expect(times(p, words).duration == 15)
    }

    @Test func speedsAreKeptWithinLimitsAndOneIsNormal() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.setSpeed(vid, TimeRange(0, 15), 10))
        #expect(p.videos[0].spine[0].speed == Segment.speedLimits.upperBound)
        try p.apply(.setSpeed(vid, TimeRange(0, 15 / Segment.speedLimits.upperBound), 1))
        #expect(p.videos[0].spine[0].speed == nil)
    }

    @Test func cuttingWordsInsideASpedUpStretch() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.setSpeed(vid, TimeRange(3, 6), 2))
        try p.apply(.deleteWords(vid, from: words[3].id, through: words[3].id))
        let r = times(p, words)
        #expect(r.wordTimes[words[3].id] == nil)
        #expect(r.wordTimes[words[2].id] == TimeRange(3, 3.5))
        // The sped-up piece now ends where w3 started in the recording (4.5).
        #expect(p.videos[0].spine.contains { $0.speed == 2 && abs($0.range.end - 4.5) < 1e-9 })
        #expect(r.keptWords.count == 9)
    }

    @Test func aFreezeFrameHoldsOneFrameAndMovesWhatFollows() throws {
        var (p, vid, words) = makeSimpleProject()
        let title = Item(start: .absolute(10), end: .absolute(11), content: .title(text: "Hi", style: "Bold"))
        try p.apply(.addLayer(vid, Layer(name: "Titles", kind: .title, items: [title])))
        try p.apply(.insertFreeze(vid, at: 4.8, duration: 2))
        let r = times(p, words)
        #expect(abs(r.duration - 17) < 1e-9)
        let spine = p.videos[0].spine
        #expect(spine.count == 3)
        #expect(spine[1].hold == 2 && abs(spine[1].range.start - 4.8) < 1e-9 && abs(spine[1].range.duration - 1 / 30) < 1e-9)
        #expect(!spine[1].startsScene)
        // Words: none in the freeze, the ones after 2 s later; w3 (4.5–5.5) is split around it.
        #expect(r.keptWords.count == 10)
        #expect(r.wordTimes[words[4].id] == TimeRange(8, 9))
        #expect(r.itemTimes[title.id] == TimeRange(12, 13))
        // Cutting part of it (4.8–6.8 on the timeline) shortens it.
        try p.apply(.deleteRange(vid, TimeRange(5, 6)))
        #expect(abs(p.videos[0].spine.compactMap(\.hold).reduce(0, +) - 1) < 1e-9)
        #expect(abs(times(p, words).duration - 16) < 1e-9)
    }

    @Test func aFreezeAtTheStartOfASceneTakesItsPlaceAsTheScenesStart() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.insertFreeze(vid, at: 6, duration: 1))
        let spine = p.videos[0].spine
        #expect(spine.count == 3 && spine[1].hold == 1 && spine[1].startsScene && !spine[2].startsScene)
        #expect(times(p, words).wordTimes[words[4].id]?.start == 7)
        // At the very end: the last frame.
        try p.apply(.insertFreeze(vid, at: 16, duration: 1))
        let last = try #require(p.videos[0].spine.last)
        #expect(last.hold == 1 && abs(last.range.end - 15) < 1e-9)
    }

    @Test func freezeOnAFreezeMakesItLongerAndSpeedLeavesItAlone() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.insertFreeze(vid, at: 3, duration: 1))
        try p.apply(.insertFreeze(vid, at: 3.5, duration: 1))
        #expect(p.videos[0].spine.compactMap(\.hold) == [2])
        try p.apply(.setSpeed(vid, TimeRange(0, 17), 2))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - (7.5 + 2)) < 1e-9)
        #expect(p.videos[0].spine.first { $0.hold != nil }?.speed == nil)
    }

    @Test func splittingAFreezeGivesTwoHolds() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.insertFreeze(vid, at: 3, duration: 2))
        try p.apply(.split(vid, at: 4))
        #expect(p.videos[0].spine.compactMap(\.hold) == [1, 1])
    }

    @Test func aShortFromASpedUpStretchKeepsItsSpeed() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.setSpeed(vid, TimeRange(3, 6), 2))
        let r = times(p, words)
        let pieces = Clips.pieces(TimeRange(3.75, 4.5), from: r)
        #expect(pieces.count == 1 && pieces[0].speed == 2 && pieces[0].range == TimeRange(4.5, 6))
    }

    @Test func speedAndHoldAreSavedAndOldFilesStillOpen() throws {
        var seg = Segment(source: SourceID(), range: TimeRange(1, 2))
        seg.speed = 1.5
        let back = try JSONDecoder().decode(Segment.self, from: JSONEncoder().encode(seg))
        #expect(back.speed == 1.5 && back.hold == nil)
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Segment(source: SourceID(), range: TimeRange(0, 1)))) as! [String: Any]
        old["speed"] = nil
        #expect(try JSONDecoder().decode(Segment.self, from: JSONSerialization.data(withJSONObject: old)).rate == 1)
    }
}
