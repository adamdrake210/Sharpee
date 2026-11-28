import AVFoundation
import os

/// A minute of real silence, to fill the sound track where a scene has no sound of its own (a
/// still image or a blank scene). An *empty* stretch at the end of a composition track doesn't
/// count towards the video's length, so a photo or end card as the last scene was cut off:
/// the video "ended" where the last real sound or picture ended. Real silence makes the tracks
/// run to the true end.
///
/// The file is made once (in the temporary folder) and opened once; `prepare()` is awaited
/// before a composition is built.
nonisolated enum Silence {
    static let seconds = 60.0
    // (AVFoundation objects aren't Sendable; this one is opened once and only read afterwards.)
    private static let lock = OSAllocatedUnfairLock<LoadedSource?>(uncheckedState: nil)

    /// The silent track, once prepared.
    static var track: AVAssetTrack? { lock.withLockUnchecked { $0?.audio } }

    /// Makes (if needed) and opens the silent file.
    static func prepare() async {
        if lock.withLockUnchecked({ $0 != nil }) { return }
        let url = FileManager.default.temporaryDirectory.appending(path: "VideoEditor-silence-60s.caf")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
                  let file = try? AVAudioFile(forWriting: url, settings: format.settings),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(48_000 * seconds)) else { return }
            buffer.frameLength = buffer.frameCapacity          // all zeros
            try? file.write(from: buffer)
        }
        guard let loaded = try? await LoadedSource.load(url) else { return }
        lock.withLockUnchecked { if $0 == nil { $0 = loaded } }
    }

    /// Fills `range` of a composition audio track with silence (or, if it isn't ready, an
    /// empty stretch as before).
    static func fill(_ range: CMTimeRange, in track: AVMutableCompositionTrack) throws {
        guard let silence = Self.track else { track.insertEmptyTimeRange(range); return }
        var at = range.start
        let end = range.end
        let chunk = CMTime(seconds: seconds - 1, preferredTimescale: 600_000)
        while at < end {
            let length = CMTimeMinimum(chunk, end - at)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: silence, at: at)
            at = at + length
        }
    }
}
