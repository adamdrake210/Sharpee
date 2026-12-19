import AVFoundation
import Testing
import EditorCore
@testable import VideoEditor

/// Lift quiet voices (AUD-003) through the real processing (`VoiceProcessor.render`): a
/// recording with a loud voice and a much quieter one, like a speaker and ChatGPT on a phone speaker
/// into the same microphone.
struct LiftQuietVoicesTests {
    private let rate = 48_000.0

    /// A 300 Hz tone at `db` (RMS) over each (start, end), silence elsewhere.
    private func makeRecording(_ url: URL, length: Double, _ parts: [(Double, Double, Double)]) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length * rate))!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(buffer.frameLength) { samples[i] = 0 }
        for (a, b, db) in parts {
            let amplitude = Float(pow(10, db / 20) * sqrt(2))      // RMS of a sine is peak / √2
            for i in Int(a * rate)..<Int(b * rate) { samples[i] = amplitude * sin(2 * .pi * 300 * Float(i) / Float(rate)) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    /// The RMS level (dB) of a file between two times.
    private func level(_ url: URL, _ a: Double, _ b: Double) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        file.framePosition = AVAudioFramePosition(a * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount((b - a) * rate))!
        try file.read(into: buffer)
        let s = buffer.floatChannelData![0]
        var sum = 0.0
        for i in 0..<Int(buffer.frameLength) { sum += Double(s[i] * s[i]) }
        return 10 * log10(max(sum / Double(buffer.frameLength), 1e-14))
    }

    @Test func theQuietVoiceComesUpToTheLoudOne() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiftTest-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "take.caf"), output = folder.appending(path: "lifted.caf")
        // Me 0–8 s at -20 dB, the phone 10–16 s at -42 dB, me again 18–24 s.
        let speech = [(0.0, 8.0, -20.0), (10.0, 16.0, -42.0), (18.0, 24.0, -20.0)]
        try makeRecording(input, length: 25, speech)
        let words = speech.flatMap { a, b, _ in stride(from: a, to: b - 0.29, by: 0.4).map { TimeRange($0, $0 + 0.3) } }

        try await VoiceProcessor.render(mediaURL: input, cleanup: VoiceCleanup(lift: true), words: words, to: output) { _ in }

        let me = try level(output, 2, 6), phone = try level(output, 12, 14), pause = try level(output, 8.5, 9.5)
        #expect(abs(me - -20) < 1.5, "me: \(me) dB")
        #expect(abs(phone - me) < 2, "phone \(phone) dB vs me \(me) dB")
        #expect(pause < -80, "pause: \(pause) dB")
    }

    /// Regression: reads that returned part of a reading's samples were counted as whole
    /// readings, so later readings drifted from their times (a lift landed on the speaker's words
    /// ~1 s after ChatGPT's at 101 s into a 10-minute take). A sound at 100–101 s must be
    /// read at exactly 100–101 s, at the app's rate and at a phone's.
    @Test(arguments: [48_000.0, 16_000.0]) func readingsStayOnTime(_ sampleRate: Double) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiftTest-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "long.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate))!
        second.frameLength = second.frameCapacity
        for s in 0..<120 {
            for i in 0..<Int(sampleRate) { second.floatChannelData![0][i] = s == 100 ? 0.1 * sin(Float(i) * 0.04) : 0 }
            try file.write(from: second)
        }
        let rms = try VoiceProcessor.readings(url)
        #expect(rms.count == 12_000)
        #expect(rms[9_999] == 0 && rms[10_000] > 0.05 && rms[10_099] > 0.05 && rms[10_100] == 0)
    }

    /// Without words (not transcribed yet) nothing is lifted, and the copy is still made.
    @Test func withoutATranscriptNothingIsLifted() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LiftTest-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "take.caf"), output = folder.appending(path: "lifted.caf")
        try makeRecording(input, length: 10, [(0, 4, -20), (5, 9, -42)])
        try await VoiceProcessor.render(mediaURL: input, cleanup: VoiceCleanup(lift: true), words: [], to: output) { _ in }
        #expect(abs(try level(output, 6, 8) - -42) < 1.5)
    }
}
