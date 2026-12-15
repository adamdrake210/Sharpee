import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// ⇧-click two scenes on the scene row, right-click ▸ Join Scenes: they become one, even
/// when they're different takes.
@MainActor
@Suite struct JoinScenesTests {
    /// Where scene `n` (0 = the first) starts on the timeline.
    private func sceneStart(_ session: EditorSession, _ n: Int) -> Double {
        let starts = session.resolved.segments.filter { $0.index == 0 || session.video.startsScene($0.index) }
        return starts[n].timeline.start
    }

    private func sceneCount(_ session: EditorSession) -> Int {
        1 + session.video.spine.indices.filter { session.video.startsScene($0) }.count
    }

    @Test func twoSelectedTakesJoinIntoOneScene() throws {
        let session = sampleSession()
        let scenes = sceneCount(session)
        let spine = session.video.spine
        // The first change of recording, and the scenes either side of it.
        let k = try #require(spine.indices.first { $0 > 0 && spine[$0].source != spine[$0 - 1].source })
        let placed = session.resolved.segments
        let before = placed[k - 1].timeline.end - 0.1, after = placed[k].timeline.start + 0.1

        session.selectScene(at: before)
        #expect(session.selectedSceneJoins.isEmpty)                  // one scene: nothing to join
        session.toggleSceneSelected(at: after)
        #expect(session.selectedSceneJoins == [spine[k].id])

        session.joinSelectedScenes()
        #expect(sceneCount(session) == scenes - 1)
        #expect(!session.video.startsScene(k))
        #expect(session.video.spine.count == spine.count)          // two takes, still separate pieces
        #expect(session.selectedSceneIDs.count == 1)                 // the joined scene stays selected

        // On the timeline: still one run per take (each with its own frames), touching.
        let runs = TimelineData(session: session).runs
        let i = try #require(runs.firstIndex { $0.segments.contains { $0.index == k } })
        #expect(runs[i].joinsPrevious && runs[i - 1].joinsNext)
        #expect(runs[i].source == spine[k].source && runs[i - 1].source == spine[k - 1].source)
        #expect(abs(runs[i - 1].time.end - runs[i].time.start) < 0.001)

        session.undo()
        #expect(sceneCount(session) == scenes)
        #expect(session.video.startsScene(k))
    }

    @Test func scenesBetweenTheSelectedOnesJoinToo() throws {
        let session = sampleSession()
        let scenes = sceneCount(session)
        try #require(scenes >= 3)
        session.selectScene(at: sceneStart(session, 0) + 0.1)
        session.toggleSceneSelected(at: sceneStart(session, 2) + 0.1)
        #expect(session.selectedSceneJoins.count == 2)
        session.joinSelectedScenes()
        #expect(sceneCount(session) == scenes - 2)
    }

    @Test func joinWithPreviousNeedsASceneBefore() {
        let session = sampleSession()
        #expect(session.previousSceneJoin(at: sceneStart(session, 0) + 0.1) == nil)
        let second = session.previousSceneJoin(at: sceneStart(session, 1) + 0.1)
        #expect(second != nil)
        if let second { session.joinScenes(second) }
        #expect(!session.video.startsScene(1))
    }
}
