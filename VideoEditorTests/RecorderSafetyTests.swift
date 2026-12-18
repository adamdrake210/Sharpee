import AVFoundation
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// A take can't keep recording after it's stopped. Regression (2026-12-13): in "ai language
/// learning", Take 2 was stopped and placed at 10:04, but its file went on recording in the
/// background through Takes 3, 4 and 5, to 34 minutes (7.5 GB of footage nobody wanted).
@MainActor
@Suite(.serialized)
struct RecorderSafetyTests {
    private func picture(at time: Double) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels)
        let buffer = try #require(pixels)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 600_000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: try #require(format),
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return try #require(sample)
    }

    @Test func twoWritersCantWriteOneFile() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "one-file-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = RecordingWriter(url: url, expectsAudio: false)
        let second = RecordingWriter(url: url, expectsAudio: false)
        for i in 0..<10 {
            first.appendVideo(try picture(at: 10 + Double(i) / 30))
            second.appendVideo(try picture(at: 10 + Double(i) / 30))
            try await Task.sleep(for: .milliseconds(33))
        }
        // Exactly one gets the file; the other is refused. Which one is a race (each writer has
        // its own queue), so the test mustn't expect the first (it failed now and then).
        let results = [await first.finish(), await second.finish()]
        #expect(results.filter { $0 }.count == 1)
        #expect([first, second].filter { $0.failure != nil }.count == 1)
        // And once it's finished, a new writer can't write over the take either.
        let third = RecordingWriter(url: url, expectsAudio: false)
        third.appendVideo(try picture(at: 20))
        #expect(await third.finish() == false)
    }

    @Test func aStoppedWriterTakesNoMorePictures() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "stopped-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingWriter(url: url, expectsAudio: false)
        for i in 0..<15 { writer.appendVideo(try picture(at: Double(i) / 30)); try await Task.sleep(for: .milliseconds(33)) }
        #expect(await writer.finish())
        let size = MediaLibrary.fileSize(url)
        for i in 15..<45 { writer.appendVideo(try picture(at: Double(i) / 30)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(MediaLibrary.fileSize(url) == size)
    }

    @Test func openingTheRecorderAgainDoesntDisturbATake() async throws {
        let session = try savedSession(Project.empty(name: "Recorder safety"))
        defer { removeProject(session) }
        let recorder = session.recorder
        recorder.mode = .camera
        let recording = Task { await recorder.testRecord([2.5], session: session) }
        #expect(await waitUntil(3) { recorder.phase == .recording })
        await recorder.open(for: session)                 // (the Record menu chosen again)
        #expect(recorder.phase == .recording)
        await recording.value
        let takes = try FileManager.default.contentsOfDirectory(atPath: session.recordingsFolder!.path).filter { $0.hasSuffix(".mov") }
        #expect(takes == ["Take 1.mov"])
        recorder.close()
    }

    @Test func aProjectCantBeLeftWhileRecording() async throws {
        let app = AppState()
        let saved = try savedSession(Project.empty(name: "Leaving"))
        defer { removeProject(saved) }
        app.open(try #require(saved.packageURL))
        let session = app.session
        #expect(session.packageURL == saved.packageURL)
        session.recorder.mode = .camera
        let recording = Task { await session.recorder.testRecord([2], session: session) }
        #expect(await waitUntil(3) { session.recorder.phase == .recording })
        #expect(!app.canLeaveProject())
        #expect(session.lastError?.contains("Stop the take first") == true)
        session.lastError = nil
        await recording.value
        #expect(app.canLeaveProject())
        session.recorder.close()
    }
}
