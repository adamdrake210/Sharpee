import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Taking a bit out of a camera take on a layer (2026-12-23: there was no easy way: moving the
/// playhead deselected the take, so S split the scene under it instead).
@MainActor @Suite(.serialized) struct SplitTakeTests {
    /// A 20 s scene with a 10 s camera take as a layer from 4 s.
    private func session() throws -> (EditorSession, ItemID) {
        var p = Project(name: "Split take")
        let scene = SourceMedia(name: "phone.mov", location: .referenced(path: "/phone.mov", bookmark: nil),
                                kind: .screen, duration: 20, fps: 30, pixelWidth: 886, pixelHeight: 1920)
        let take = SourceMedia(name: "Take 1", location: .recorded(relativePath: "recordings/Take 1.mov"),
                               kind: .camera, duration: 10, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        p.sources = [scene]
        var v = Video(name: "Main")
        v.spine = [Segment(source: scene.id, range: TimeRange(0, 20))]
        p.videos = [v]
        for op in Recordings.placeOperations(take, placement: .layer, sound: .both, at: 4, video: v.id, project: p) { try p.apply(op) }
        let s = try savedSession(p)
        let id = try #require(s.video.layers.flatMap(\.items).first?.id)
        return (s, id)
    }

    private func pieces(_ s: EditorSession) -> [TimeRange] {
        s.video.layers.flatMap(\.items).compactMap { s.resolved.itemTimes[$0.id] }.sorted { $0.start < $1.start }
    }

    @Test func splitHereTwiceAndDeleteTheMiddle() throws {
        let (s, id) = try session()
        defer { removeProject(s) }
        #expect(s.splitItem(id, at: 7))
        #expect(s.playhead == 7)
        guard case .item(let after) = s.selection else { Issue.record("the part after isn't selected"); return }
        #expect(s.splitItem(after, at: 9))
        // Select the middle part (7–9) and delete it: 4–7 and 9–14 are left.
        let middle = try #require(s.video.layers.flatMap(\.items).first { abs((s.resolved.itemTimes[$0.id]?.start ?? 0) - 7) < 0.01 })
        s.selection = .item(middle.id)
        s.deleteSelection()
        let left = pieces(s)
        #expect(left.count == 2)
        #expect(abs(left[0].start - 4) < 0.01 && abs(left[0].end - 7) < 0.01)
        #expect(abs(left[1].start - 9) < 0.01 && abs(left[1].end - 14) < 0.01)
        // The scene under it isn't touched.
        #expect(s.video.spine.count == 1 && s.resolved.duration == 20)
    }

    @Test func notTooCloseToAnEnd() throws {
        let (s, id) = try session()
        defer { removeProject(s) }
        #expect(!s.splitItem(id, at: 4.01))
        #expect(s.video.layers.flatMap(\.items).count == 1)
    }
}
