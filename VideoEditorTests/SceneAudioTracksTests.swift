import AVFoundation
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The scenes' sound is on one composition track per sound file: AVPlayer goes silent when a
/// single track switches from a mono recording to a stereo clip (as in a real long video).
@MainActor @Suite struct SceneAudioTracksTests {
    /// A short silent sound file with `channels` channels.
    func soundFile(_ name: String, channels: AVAudioChannelCount) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID()).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 2))
        buffer.frameLength = buffer.frameCapacity
        try file.write(from: buffer)
        return url
    }

    @Test func monoAndStereoScenesGetTracksOfTheirOwn() async throws {
        let monoURL = try soundFile("mono", channels: 1), stereoURL = try soundFile("stereo", channels: 2)
        defer { try? FileManager.default.removeItem(at: monoURL); try? FileManager.default.removeItem(at: stereoURL) }
        var project = Project(name: "Mixed")
        let mono = SourceMedia(name: "Take", location: .referenced(path: monoURL.path, bookmark: nil), kind: .audio,
                               duration: 2, fps: 30, pixelWidth: 0, pixelHeight: 0)
        let stereo = SourceMedia(name: "Intro", location: .referenced(path: stereoURL.path, bookmark: nil), kind: .audio,
                                 duration: 2, fps: 30, pixelWidth: 0, pixelHeight: 0)
        project.sources = [mono, stereo]
        var video = Video(name: "Long-form")
        video.spine = [Segment(source: mono.id, range: TimeRange(0, 1)), Segment(source: stereo.id, range: TimeRange(0, 2)),
                       Segment(source: mono.id, range: TimeRange(1, 2))]
        video.spine[1].volume = 0                    // the intro muted, as in a real long video
        project.videos = [video]
        let resolved = ResolvedVideo(project: project, video: video)
        let loaded = [mono.id: try await LoadedSource.load(monoURL), stereo.id: try await LoadedSource.load(stereoURL)]

        let (composition, _, mix) = try CompositionBuilder.build(resolved, sources: loaded)
        let tracks = composition.tracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        // Each track plays from one file only.
        for track in tracks {
            let files = Set(track.segments.filter { !$0.isEmpty }.compactMap { $0.sourceURL?.lastPathComponent })
            #expect(files.count == 1)
        }
        // Both have their volumes (the muted intro on its track).
        #expect(mix?.inputParameters.count == 2)
        #expect(abs(composition.duration.seconds - 4) < 0.01)
    }

    /// Regression (2026-12-18): in "Duolingo" the phone take's voice (the camera on a layer,
    /// mono) was silent in the preview: it went onto the sound track the intro's music (stereo)
    /// had used earlier on a layer. Layer sounds now get a track per file too.
    @Test func layerSoundsFromDifferentFilesGetTracksOfTheirOwn() async throws {
        let monoURL = try soundFile("voice", channels: 1), stereoURL = try soundFile("music", channels: 2)
        let sceneURL = try soundFile("scene", channels: 1)
        defer { [monoURL, stereoURL, sceneURL].forEach { try? FileManager.default.removeItem(at: $0) } }
        var project = Project(name: "Layers")
        func source(_ name: String, _ url: URL) -> SourceMedia {
            SourceMedia(name: name, location: .referenced(path: url.path, bookmark: nil), kind: .audio,
                        duration: 2, fps: 30, pixelWidth: 0, pixelHeight: 0)
        }
        let scene = source("Scene", sceneURL), music = source("Music", stereoURL), voice = source("Voice", monoURL)
        project.sources = [scene, music, voice]
        var video = Video(name: "Long-form")
        video.spine = [Segment(source: scene.id, range: TimeRange(0, 2)), Segment(source: scene.id, range: TimeRange(0, 2))]
        // Music from 0 to 1 s, then the voice from 2 s: the music's track is free by then.
        video.layers = [Layer(name: "Music", kind: .music, items: [Item(start: .absolute(0), end: .absolute(1), content: .media(music.id, speechLocked: false))]),
                        Layer(name: "Voice", kind: .sound, items: [Item(start: .absolute(2), end: .absolute(4), content: .media(voice.id, speechLocked: false))])]
        project.videos = [video]
        let resolved = ResolvedVideo(project: project, video: video)
        let loaded = [scene.id: try await LoadedSource.load(sceneURL), music.id: try await LoadedSource.load(stereoURL),
                      voice.id: try await LoadedSource.load(monoURL)]
        let (composition, _, _) = try CompositionBuilder.build(resolved, sources: loaded)
        let tracks = composition.tracks(withMediaType: .audio)
        #expect(tracks.count == 3)                    // the scene's, the music's and the voice's
        for track in tracks {
            let files = Set(track.segments.filter { !$0.isEmpty }.compactMap { $0.sourceURL?.lastPathComponent })
            #expect(files.count == 1)
        }
    }
}

