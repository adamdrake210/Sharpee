import CoreMedia
import Testing
@testable import VideoEditor

/// Picking the camera's format (REC-007).
struct CameraFormatTests {
    private func choice(_ w: Int32, _ h: Int32, _ rates: [(Double, Double)]) -> FormatChoice {
        FormatChoice(size: CMVideoDimensions(width: w, height: h), rates: rates)
    }

    /// Regression: the DJI Osmo Pocket 4P reports 30 fps as 30.00003, so no format passed and
    /// the camera stayed on its first one (1080×1920 portrait), small in the middle of the preview.
    @Test func osmoPocketGets4K() {
        let thirty = (30.00003000003, 30.00003000003), others = [(25.0, 25.0), (24.0000384, 24.0000384)]
        let formats = [choice(1080, 1920, [thirty] + others), choice(1728, 3072, [thirty] + others),
                       choice(1920, 1080, [thirty] + others), choice(3840, 2160, [thirty] + others)]
        #expect(FormatChoice.best(formats) == 3)
    }

    @Test func skipsFormatsWiderThan4KOrWithout30fps() {
        let formats = [choice(1920, 1080, [(1, 30)]), choice(4096, 2160, [(1, 30)]), choice(2560, 1440, [(60, 60)])]
        #expect(FormatChoice.best(formats) == 0)
        #expect(FormatChoice.best([choice(1920, 1080, [(25, 25)])]) == nil)
    }

    @Test func prefersLandscapeOnATie() {
        #expect(FormatChoice.best([choice(1080, 1920, [(30, 30)]), choice(1920, 1080, [(30, 30)])]) == 1)
    }
}
