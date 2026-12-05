import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Sidebar ▸ right-click a file ▸ Add to Timeline (and dragging it there): a take already in
/// the project goes in as a scene or on a layer, reusing the same source (and its words).
@MainActor @Suite struct AddToTimelineTests {
    /// The sample project plus a 5-second "Take 2" recorded into it (a stand-in file).
    func sessionWithTake() throws -> (EditorSession, SourceMedia) {
        var (project, _) = SampleProject.make()
        let take = SourceMedia(name: "Take 2", location: .recorded(relativePath: "recordings/Take 2.mov"),
                               kind: .camera, duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        project.sources.append(take)
        let session = try savedSession(project)
        let folder = try #require(session.packageURL).appending(path: "recordings")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: folder.appending(path: "Take 2.mov"))
        return (session, take)
    }

    @Test func asANewSceneAtThePlayhead() async throws {
        let (session, take) = try sessionWithTake()
        defer { removeProject(session) }
        let before = session.resolved.duration
        let sources = session.project.sources.count
        session.seek(to: 0)
        session.addToTimeline(take, asScene: true)
        #expect(await waitUntil { session.video.spine.contains { $0.source == take.id } })
        #expect(abs(session.resolved.duration - (before + 5)) < 1e-6)
        #expect(session.resolved.segments.first?.segment.source == take.id)     // at the start
        #expect(session.project.sources.count == sources)                       // the same source, not a copy
    }

    @Test func onALayerAtThePlayhead() async throws {
        let (session, take) = try sessionWithTake()
        defer { removeProject(session) }
        let before = session.resolved.duration
        session.seek(to: 1)
        session.addToTimeline(take, asScene: false)
        let isTake = { (item: Item) in if case .media(take.id, _) = item.content { true } else { false } }
        #expect(await waitUntil { session.video.layers.flatMap(\.items).contains(where: isTake) })
        #expect(session.resolved.duration == before)                            // the video keeps its length
        let item = try #require(session.video.layers.flatMap(\.items).first(where: isTake))
        #expect(session.resolved.itemTimes[item.id].map { abs($0.start - 1) < 1e-6 } == true)
    }

    @Test func aSceneNeverCutsAWordInHalf() {
        let session = sampleSession()
        let r = session.resolved
        let word = try! #require(r.keptWords.compactMap { r.wordTimes[$0] }.first { $0.duration > 0.2 && $0.start > 1 })
        let inside = word.start + word.duration / 2
        let t = session.sceneInsertTime(near: inside)
        #expect(t <= inside && (t == word.start || r.segments.contains { $0.timeline.start == t }))
    }
}
