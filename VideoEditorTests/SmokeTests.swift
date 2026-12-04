import Testing
@testable import VideoEditor

@Suite struct SmokeTests {
    @Test func theTestHostStartsWithTheSample() {
        #expect(AppState.isRunningTests)
        #expect(AppState().session.packageURL == nil)
    }
}
