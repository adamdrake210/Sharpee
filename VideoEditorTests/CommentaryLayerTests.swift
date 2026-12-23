import Testing
@testable import VideoEditor

/// Camera ▸ As a layer plays the video along with the take, so you can comment on it while you
/// watch (2026-12-23: the scene didn't play, so there was nothing to comment on).
@Suite struct CommentaryLayerTests {
    @Test func onlyACameraLayerOverAVideoPlaysAlong() {
        #expect(Recorder.playsVideoAlong(mode: .camera, placement: .layer, overPlayback: false, videoIsEmpty: false))
        // Into the scene: the take is inserted, there's nothing to watch.
        #expect(!Recorder.playsVideoAlong(mode: .camera, placement: .scene, overPlayback: false, videoIsEmpty: false))
        // An empty video: the take becomes the video.
        #expect(!Recorder.playsVideoAlong(mode: .camera, placement: .layer, overPlayback: false, videoIsEmpty: true))
        // Screen over playback has its own play-along; full-frame layers cover the video.
        #expect(!Recorder.playsVideoAlong(mode: .screenOnly, placement: .layer, overPlayback: true, videoIsEmpty: false))
        #expect(!Recorder.playsVideoAlong(mode: .screenAndCamera, placement: .layer, overPlayback: false, videoIsEmpty: false))
        #expect(!Recorder.playsVideoAlong(mode: .phoneAndCamera, placement: .layer, overPlayback: false, videoIsEmpty: false))
    }
}
