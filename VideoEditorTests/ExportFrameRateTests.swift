import AVFoundation
import Testing
@testable import VideoEditor

/// Regression (2026-12-19, Adam: "I just exported it, and it was 8 GB"): a 4K take that lost
/// some pictures averaged 29.43 fps, wasn't snapped to a standard rate, and the export used
/// the file's shortest gap between two frames (1/150 s) instead: 150 fps at 90 Mb/s.
struct ExportFrameRateTests {
    @Test func aTakeThatLostPicturesStillExportsAtItsRealRate() {
        #expect(LoadedSource.frameDuration(fps: 29.43) == CMTime(value: 1001, timescale: 30000))
        #expect(LoadedSource.frameDuration(fps: 30.002) == CMTime(value: 1, timescale: 30))
        #expect(LoadedSource.frameDuration(fps: 24) == CMTime(value: 1, timescale: 24))
        #expect(LoadedSource.frameDuration(fps: 59.9) == CMTime(value: 1001, timescale: 60000))
    }

    @Test func anOddRateIsRoundedAndNeverAbove60() {
        #expect(LoadedSource.frameDuration(fps: 15) == CMTime(value: 1, timescale: 15))
        #expect(LoadedSource.frameDuration(fps: 120) == CMTime(value: 1, timescale: 60))
        #expect(LoadedSource.frameDuration(fps: 0) == CMTime(value: 1, timescale: 30))
    }

    @Test func theExportBitRateFollowsTheRate() {
        #expect(Exporter.bitRate(fps: 30) == 18_000_000)
        #expect(Exporter.bitRate(fps: 1 / CMTime(value: 1001, timescale: 30000).seconds) == 18_000_000)
    }
}
