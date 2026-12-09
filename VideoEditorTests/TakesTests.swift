import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The Takes list (REC-002, brief §5.10): every recording in the project's recordings folder,
/// even undone ones, grouped into takes, with whether each is used.
@MainActor @Suite struct TakesTests {
    @Test func filesAreGroupedIntoTakes() {
        let groups = TakeList.group(["Take 1.mov", "Take 2 screen.mov", "Take 2 camera.mov", "Take 2 computer sound.m4a",
                                     "Take 3 voice.m4a", "takes.json", "notes.txt", "Take 10.mov"])
        #expect(Set(groups.keys) == ["Take 1", "Take 2", "Take 3", "Take 10"])
        #expect(groups["Take 2"]?.count == 3)
    }

    @Test func aTakesModeComesFromItsFilesOrWhatWasSaved() {
        #expect(TakeList.mode(of: ["Take 2 screen.mov", "Take 2 camera.mov"], saved: nil) == .screenAndCamera)
        #expect(TakeList.mode(of: ["Take 3 voice.m4a"], saved: nil) == .voice)
        #expect(TakeList.mode(of: ["Take 1.mov"], saved: nil) == .camera)
        #expect(TakeList.mode(of: ["Take 1.mov"], saved: .screenOnly) == .screenOnly)
        #expect(TakeList.takeName(of: URL(fileURLWithPath: "/x/Take 4 camera.mov")) == "Take 4")
    }

    @Test func theFolderIsListedNewestFirstWithScreenBeforeCamera() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Takes-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Take 1.mov", "Take 2 camera.mov", "Take 2 screen.mov", "Take 2 computer sound.m4a"] {
            try Data([1]).write(to: folder.appending(path: name))
        }
        // Take 1 recorded first.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: folder.appending(path: "Take 1.mov").path)
        TakeList.remember(.screenOnly, take: "Take 1", in: folder)
        let takes = TakeList.takes(in: folder)
        #expect(takes.map(\.name) == ["Take 2", "Take 1"])
        #expect(takes[0].mode == .screenAndCamera)
        #expect(takes[0].files.map(\.lastPathComponent) == ["Take 2 screen.mov", "Take 2 camera.mov"])
        #expect(takes[0].computerSound?.lastPathComponent == "Take 2 computer sound.m4a")
        #expect(takes[1].mode == .screenOnly)
    }

    /// A take whose source was taken out by undo is "not used"; one in the video is found there.
    @Test func aTakeIsUsedOnlyWhileItsSourceIsInAVideo() throws {
        let session = try savedSession(Project.empty(name: "Takes test"))
        defer { removeProject(session) }
        let folder = try #require(session.recordingsFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Take 1.mov")
        try Data([1]).write(to: file)
        let take = try #require(session.takes.first)
        #expect(session.videos(using: take).isEmpty)
        #expect(session.firstTime(of: take) == nil)

        let source = SourceMedia(name: "Take 1", location: .recorded(relativePath: "recordings/Take 1.mov"), kind: .camera, duration: 5,
                                  fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        session.perform([.addSource(source), .insertScene(session.videoID, Segment(source: source.id, range: TimeRange(0, 5)), at: 0)],
                        label: "Record")
        #expect(session.source(recordedAt: file)?.id == source.id)
        #expect(session.videos(using: take).map(\.id) == [session.videoID])
        #expect(session.firstTime(of: take) == 0)
        session.undo()
        #expect(session.videos(using: take).isEmpty)        // the file is still listed, as not used
        #expect(session.takes.count == 1)
    }

    /// Renaming a take: the list shows the new name, its recordings in the project take it (with
    /// " screen"/" camera" kept), the files keep theirs, and it's found again after a reopen.
    @Test func aTakeCanBeRenamed() throws {
        let session = try savedSession(Project.empty(name: "Rename take test"))
        defer { removeProject(session) }
        let folder = try #require(session.recordingsFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["Take 2 screen.mov", "Take 2 camera.mov"] { try Data([1]).write(to: folder.appending(path: name)) }
        let screen = SourceMedia(name: "Take 2 screen", location: .recorded(relativePath: "recordings/Take 2 screen.mov"), kind: .screen,
                                 duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        session.perform([.addSource(screen)], label: "Record")
        let take = try #require(session.takes.first)
        #expect(take.title == "Take 2")

        session.renameTake(take, to: "  Intro ")
        #expect(session.takes.map(\.title) == ["Intro"])
        #expect(session.takes.map(\.name) == ["Take 2"])                       // still the same take
        #expect(session.project.source(screen.id)?.name == "Intro screen")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "Take 2 camera.mov").path))
        #expect(TakeList.displayName(of: folder.appending(path: "Take 2 camera.mov")) == "Intro camera")
        #expect(TakeList.takes(in: folder).first?.title == "Intro")              // kept on disk

        // An empty name changes nothing; the old name puts it back to "Take 2".
        session.renameTake(try #require(session.takes.first), to: "  ")
        #expect(session.takes.first?.title == "Intro")
        session.renameTake(try #require(session.takes.first), to: "Take 2")
        #expect(session.takes.first?.title == "Take 2")
        #expect(TakeList.titles(in: folder).isEmpty)
        #expect(session.project.source(screen.id)?.name == "Take 2 screen")
    }
}

/// Regression: a take that finished and was then undone came up as "A recording didn't finish"
/// every time the project opened (its file isn't in the project any more).
@MainActor @Suite struct InterruptedTakeTests {
    @Test func onlyTakesThatNeverFinishedCountAsInterrupted() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Interrupted-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let undone = folder.appending(path: "Take 1.mov"), crashed = folder.appending(path: "Take 2.mov")
        TakeList.remember(.camera, take: "Take 1", in: folder)          // finished, then undone
        let found = EditorSession.interruptedTakes([undone, crashed, folder.appending(path: "takes.json")], sources: [], folder: folder)
        #expect(found == [crashed])
    }
}
