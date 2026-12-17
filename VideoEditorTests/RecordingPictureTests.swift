import AVFoundation
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Recordings that lose pictures say so, and takes for a project on a drive are recorded onto
/// the Mac. Regression (2026-12-15): "ai language learning" froze for half a second at 0:18,
/// every time. Take 1 had no pictures for 0.47 s there (and 7 s in all, in 11 places): the
/// recorder quietly threw pictures away whenever the writer was busy, and nobody knew.
struct RecordingPictureTests {
    /// A small picture at `time` (host-clock seconds), lasting a 30th of a second.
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

    /// Pictures arrive like a camera sends them, one every 30th of a second (the encoder only
    /// takes a few at once, so pushing them all at once would fill the waiting list).
    private func camerasPace() async throws { try await Task.sleep(for: .milliseconds(33)) }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "picture-test-\(UUID()).mov")
    }

    @Test func aHoleInThePicturesIsCounted() async throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingWriter(url: url, expectsAudio: false)
        // 1 s of pictures, nothing for half a second, then 1 s more.
        for i in 0..<30 { writer.appendVideo(try picture(at: 100 + Double(i) / 30)); try await camerasPace() }
        for i in 0..<30 { writer.appendVideo(try picture(at: 101.5 + Double(i) / 30)); try await camerasPace() }
        #expect(await writer.finish())
        let report = writer.pictureReport
        #expect(report.gaps == 1)
        #expect(abs(report.missing - 0.5) < 0.05)
        #expect(report.writerDropped == 0)
    }

    @Test func steadyPicturesHaveNoHoles() async throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingWriter(url: url, expectsAudio: false)
        for i in 0..<60 { writer.appendVideo(try picture(at: 50 + Double(i) / 30)); try await camerasPace() }
        #expect(await writer.finish())
        #expect(writer.pictureReport == RecordingWriter.PictureReport())
        // Every picture is in the file.
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        #expect(abs(try await track.load(.timeRange).duration.seconds - 2) < 0.05)
    }

    /// A burst the encoder can't take at once (as when the disk stalls for a moment) waits
    /// instead of being thrown away: every picture ends up in the file.
    @Test func picturesWaitWhileTheWriterIsBusy() async throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingWriter(url: url, expectsAudio: false)
        for i in 0..<10 { writer.appendVideo(try picture(at: 20 + Double(i) / 30)) }
        #expect(await writer.finish())
        #expect(writer.pictureReport.writerDropped == 0)
        let reader = try AVAssetReader(asset: AVURLAsset(url: url))
        let track = try #require(try await reader.asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += CMSampleBufferGetNumSamples(sample) }
        #expect(count == 10)
    }

    /// Regression (2026-12-17): a 4K take lost 81 pictures in 11 places when the encoder
    /// stalled for about a second at a time; only 12 pictures could wait. Now 2 seconds' worth
    /// waits (copied, so the camera keeps its buffers) and none are lost.
    @Test func aSecondLongStallLosesNoPictures() async throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingWriter(url: url, expectsAudio: false)
        writer.appendVideo(try picture(at: 30))                 // the file starts
        writer.pretendBusy(true)                                // the encoder stalls for 1.6 s
        for i in 1..<50 { writer.appendVideo(try picture(at: 30 + Double(i) / 30)) }
        writer.pretendBusy(false)
        #expect(await writer.finish())
        #expect(writer.pictureReport == RecordingWriter.PictureReport())
        let reader = try AVAssetReader(asset: AVURLAsset(url: url))
        let track = try #require(try await reader.asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += CMSampleBufferGetNumSamples(sample) }
        #expect(count == 50)
    }

    /// A waiting picture's copy is its own memory with the same pixels and time.
    @Test func aCopiedPictureIsTheSame() throws {
        let original = try picture(at: 12.5)
        let source = try #require(CMSampleBufferGetImageBuffer(original))
        CVPixelBufferLockBaseAddress(source, [])
        let bytes = try #require(CVPixelBufferGetBaseAddress(source)).assumingMemoryBound(to: UInt8.self)
        for i in 0..<(CVPixelBufferGetBytesPerRow(source) * 64) { bytes[i] = UInt8(i % 251) }
        CVPixelBufferUnlockBaseAddress(source, [])
        let copied = try #require(RecordingWriter.ownCopy(of: original))
        let copy = try #require(CMSampleBufferGetImageBuffer(copied))
        #expect(copy !== source)
        #expect(CMSampleBufferGetPresentationTimeStamp(copied).seconds == 12.5)
        #expect(CVPixelBufferGetPixelFormatType(copy) == kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(copy, .readOnly)
        CVPixelBufferLockBaseAddress(source, .readOnly)
        let a = try #require(CVPixelBufferGetBaseAddress(source)), b = try #require(CVPixelBufferGetBaseAddress(copy))
        let rowA = CVPixelBufferGetBytesPerRow(source), rowB = CVPixelBufferGetBytesPerRow(copy)
        #expect((0..<64).allSatisfy { memcmp(a + $0 * rowA, b + $0 * rowB, 64 * 4) == 0 })
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
        CVPixelBufferUnlockBaseAddress(copy, .readOnly)
    }

    @Test func theWarningSaysHowMuchAndWhy() throws {
        var report = RecordingWriter.PictureReport(gaps: 3, missing: 1.4, writerDropped: 0, cameraDropped: 0)
        let camera = try #require(Recorder.missingPictureNotice(report, take: "Take 3"))
        #expect(camera.title == "Take 3 is missing 1.4 s of picture")
        #expect(camera.text.contains("In 3 places"))
        #expect(camera.text.contains("The camera sent no picture"))
        report.writerDropped = 12
        let disk = try #require(Recorder.missingPictureNotice(report, take: "Take 3"))
        #expect(disk.text.contains("12 pictures were dropped because the Mac fell behind saving them"))
        #expect(!disk.text.contains("The camera sent no picture"))
        #expect(!disk.text.contains("hub"))                   // not the cable's fault (2026-12-17)
        #expect(camera.text.contains("hub"))
        // A blink isn't worth a warning.
        #expect(Recorder.missingPictureNotice(.init(gaps: 1, missing: 0.1), take: "Take 1") == nil)
    }

    @Test func aTakeRecordedOnTheMacMovesIntoTheProject() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "staging-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = ProjectID()
        let staging = RecordingStaging.folder(for: project, computerFolder: root.appending(path: "Projects"))
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let take = staging.appending(path: "Take 2.mov"), sound = staging.appending(path: "Take 2 computer sound.m4a")
        try Data("picture".utf8).write(to: take)
        try Data("sound".utf8).write(to: sound)
        let recordings = root.appending(path: "Drive/My video.vedproj/recordings")
        let moved = try await RecordingStaging.moveIntoProject([take, sound], recordings: recordings)
        #expect(moved.map(\.lastPathComponent) == ["Take 2.mov", "Take 2 computer sound.m4a"])
        #expect(moved.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(!FileManager.default.fileExists(atPath: staging.path))      // its folder on the Mac is tidied away
        #expect(RecordingStaging.isOnComputer(recordings))                   // (a temporary folder is on the Mac)
    }

    @Test func aTakeLeftOnTheMacIsCollectedWhenTheProjectOpens() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "staging-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = ProjectID()
        let computer = root.appending(path: "Projects")
        let staging = RecordingStaging.folder(for: project, computerFolder: computer)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("picture".utf8).write(to: staging.appending(path: "Take 4.mov"))
        let recordings = root.appending(path: "Drive/My video.vedproj/recordings")
        RecordingStaging.collectLeftovers(for: project, computerFolder: computer, recordings: recordings)
        #expect(FileManager.default.fileExists(atPath: recordings.appending(path: "Take 4.mov").path))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }
}
