import AVFoundation
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The scenes' sound is on one composition track per sound file: AVPlayer goes silent when a
/// single track switches from a mono recording to a stereo clip (as in "The C1 Plan").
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
        video.spine[1].volume = 0                    // the intro muted, as in The C1 Plan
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
}
