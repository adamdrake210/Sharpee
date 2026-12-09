import AVFoundation
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Files on a camera or memory card are copied into the project, so the video still plays when
/// the card is out (regression: a DJI clip imported straight off the Osmo Pocket went missing,
/// black and silent, as soon as the camera was used as a webcam); Locate… finds a missing file;
/// the recorder says plainly where a take will go.
@MainActor @Suite struct CardMediaTests {
    /// A folder standing in for a camera card, with one stand-in clip.
    func card(_ name: String = "DJI_0016.MP4", bytes: Int = 300_000) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "card-\(UUID())/DCIM/DJI_001")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    /// A real sound file `seconds` long (silence), which `MediaFiles.probe` can read.
    func soundFile(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "sound-\(UUID()).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 8000)))
        buffer.frameLength = buffer.frameCapacity
        try file.write(from: buffer)
        return url
    }

    @Test func recognisesCameraCards() {
        #expect(MediaFiles.isOnCard(URL(fileURLWithPath: "/Volumes/Pocket4P/DCIM/DJI_001/DJI_0016.MP4")))
        #expect(!MediaFiles.isOnCard(URL(fileURLWithPath: NSHomeDirectory() + "/Movies/DJI_0016.MP4")))
        // A DCIM folder copied onto this Mac's own disk isn't a card.
        #expect(!MediaFiles.isOnCard(URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/DCIM/DJI_0016.MP4")))
    }

    @Test func copiesIntoTheProjectOnceAndKeepsBothOfTwoDifferentFiles() async throws {
        let session = try savedSession(Project.empty(name: "Card"))
        defer { removeProject(session) }
        let package = try #require(session.packageURL)
        let clip = try card()

        let copy = try await MediaFiles.copyIntoProject(clip, package: package)
        #expect(copy == package.appending(path: "media/DJI_0016.MP4"))
        #expect(MediaLibrary.fileSize(copy) == 300_000)
        // Added again: the same copy, not a second one.
        #expect(try await MediaFiles.copyIntoProject(clip, package: package) == copy)
        // A different clip with the same name (another card): kept alongside.
        let other = try card(bytes: 1000)
        #expect(try await MediaFiles.copyIntoProject(other, package: package).lastPathComponent == "DJI_0016 2.MP4")
        let left = try FileManager.default.contentsOfDirectory(atPath: package.appending(path: "media").path)
        #expect(!left.contains { $0.hasSuffix(".partial") })
    }

    @Test func aProjectUsingACardsFileCopiesItIn() async throws {
        let clip = try card()
        var project = Project.empty(name: "Card")
        let source = SourceMedia(name: "DJI_0016.MP4", location: .referenced(path: clip.path, bookmark: nil),
                                 kind: .camera, duration: 5, fps: 30, pixelWidth: 3840, pixelHeight: 2160)
        try project.apply(.appendMedia(project.videos[0].id, source))
        let session = try savedSession(project)
        defer { removeProject(session) }

        // (Tests have no real card: this folder stands in for one.)
        let task = session.copySourcesOffCards(isOnCard: { $0.path.contains("/DCIM/") })
        await task?.value
        #expect(session.project.source(source.id)?.location == .collected(relativePath: "media/DJI_0016.MP4"))
        #expect(session.copyingMedia.isEmpty)
        // The card can go: the video still finds its file.
        try FileManager.default.removeItem(at: clip)
        #expect(session.missingSources.isEmpty)
        // One undo puts it back on the card.
        session.undo()
        #expect(session.project.source(source.id)?.location == .referenced(path: clip.path, bookmark: nil))
        #expect(session.missingSources.map(\.id) == [source.id])
    }

    @Test func locateUsesTheSameRecordingOnly() async throws {
        let original = try soundFile(seconds: 2)
        var project = Project.empty(name: "Locate")
        var source = try await MediaFiles.probe(original)
        source.location = .referenced(path: "/Volumes/Gone/DCIM/sound.wav", bookmark: nil)
        try project.apply(.appendMedia(project.videos[0].id, source))
        let session = try savedSession(project)
        defer { removeProject(session) }
        #expect(session.missingSources.map(\.id) == [source.id])

        // A different recording (another length) is refused.
        await session.relink(source, to: try soundFile(seconds: 6))
        #expect(session.lastError?.contains("Choose the same recording") == true)
        #expect(session.missingSources.count == 1)

        // The same one is used from where it is now.
        session.lastError = nil
        await session.relink(source, to: original)
        #expect(session.missingSources.isEmpty)
        #expect(session.project.source(source.id)?.location.path == original.path)
    }

    @Test func theRecorderSaysWhereTheTakeGoes() throws {
        let session = try savedSession(EditorSession.sample().project)
        defer { removeProject(session) }
        let recorder = session.recorder
        let (mode, placement, sound, mic) = (recorder.mode, recorder.placement, recorder.sound, recorder.micID)
        defer { recorder.placement = placement; recorder.sound = sound }
        recorder.mode = .camera
        recorder.micID = "a microphone"
        let panel = RecorderPanel(session: session)

        recorder.placement = .scene
        #expect(panel.recordTitle == "Record into the Scene")
        #expect(panel.mutedVoiceWarning == nil)
        recorder.placement = .layer
        recorder.sound = .keepScene
        #expect(panel.recordTitle == "Record as a Layer")
        #expect(panel.mutedVoiceWarning?.contains("won't be heard") == true)
        recorder.sound = .recording
        #expect(panel.mutedVoiceWarning == nil)
        recorder.mode = mode
        recorder.micID = mic
    }
}
