import AVFoundation
import MediaToolbox

/// Makes sound louder than 100% (AUD-001). AVAudioMix volumes stop at 1.0, so for boosts an
/// "audio processing tap" is attached to the track: a small function AVFoundation calls with
/// every block of samples (about 20 ms) on their way to the speakers or the export, which
/// multiplies them by the boost for that moment. Peaks that would go past full scale are
/// rounded off softly instead of clipping harshly.
///
/// Works the same in the preview (AVPlayerItem) and the export (AVAssetReaderAudioMixOutput).
nonisolated final class GainSchedule: @unchecked Sendable {
    /// Stretches (composition time, seconds) and their boost (> 1), in time order.
    private let stretches: [(start: Double, end: Double, gain: Float)]
    /// Set when AVFoundation says what sample format it will hand us; only 32-bit float is boosted.
    fileprivate var isFloat = false
    /// The gain used for the previous block, to glide to the next instead of jumping.
    fileprivate var lastGain: Float = 1

    init(_ stretches: [(start: Double, end: Double, gain: Float)]) { self.stretches = stretches }

    func gain(at t: Double) -> Float {
        stretches.first { $0.start <= t && t < $0.end }?.gain ?? 1
    }

    /// A tap that applies this schedule, for `AVMutableAudioMixInputParameters.audioTapProcessor`.
    func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            // The tap keeps this schedule alive until it's finalised.
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(self).toOpaque()),
            init: GainTapCallbacks.initialize, finalize: GainTapCallbacks.finalize,
            prepare: GainTapCallbacks.prepare, unprepare: nil, process: GainTapCallbacks.process)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return status == noErr ? tap : nil
    }
}

/// The C callbacks the tap calls. They can't capture anything, so the schedule travels in the
/// tap's "storage" pointer.
nonisolated enum GainTapCallbacks {
    static let initialize: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
        storageOut.pointee = clientInfo
    }

    static let finalize: MTAudioProcessingTapFinalizeCallback = { tap in
        Unmanaged<GainSchedule>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
    }

    static let prepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
        let schedule = Unmanaged<GainSchedule>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        let f = format.pointee
        schedule.isFloat = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && f.mBitsPerChannel == 32
    }

    static let process: MTAudioProcessingTapProcessCallback = { tap, frames, _, buffers, framesOut, flagsOut in
        var range = CMTimeRange()
        guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr else { return }
        let schedule = Unmanaged<GainSchedule>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        let target = schedule.gain(at: range.start.seconds)
        let from = schedule.lastGain
        schedule.lastGain = target
        guard schedule.isFloat, target != 1 || from != 1 else { return }
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.bindMemory(to: Float.self, capacity: count)
            let step = count > 1 ? (target - from) / Float(count - 1) : 0
            for i in 0..<count {
                var x = samples[i] * (from + step * Float(i))
                // Soft limit: above 0.8, round off towards 1.0 instead of clipping.
                let a = abs(x)
                if a > 0.8 { x = (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((a - 0.8) / 0.2)) }
                samples[i] = x
            }
        }
    }
}
