import Foundation

/// Measures how late a camera's pictures arrive compared with the microphone, from a clap
/// recorded in front of the camera ("Check sync with a clap" in the recorder).
///
/// An iPhone used as a camera (Continuity Camera) sends its pictures over the air, and they're
/// timed when they reach the Mac, a few hundred milliseconds after they were taken; a USB
/// microphone's sound arrives almost at once. So the sound comes before the picture. The delay
/// stays much the same for a camera, so it's measured once and taken off every picture.
///
/// The clap: in the sound, the moment it gets loud. In the picture, the hands move fastest just
/// before they meet, then stop: the meeting is the frame where the movement drops away after its peak.
public enum SyncCheck {
    /// One sound level reading: a host-clock time and the loudest sample from then (0…1).
    public struct Level: Sendable { public var time: Double; public var value: Double
        public init(time: Double, value: Double) { self.time = time; self.value = value } }

    public enum Failure: Error, Equatable { case noClapHeard, noClapSeen }

    /// The picture's delay in seconds (positive: the picture is late). `sound`: readings in time
    /// order (one per few milliseconds is plenty); `motion`: for each picture, its time and how
    /// much it changed from the one before.
    public static func pictureDelay(sound: [Level], motion: [Level]) throws -> Double {
        // The clap in the sound: far louder than the usual level, at the first reading that
        // gets to half its loudness.
        guard let loudest = sound.map(\.value).max(), loudest > 0.05,
              loudest > 6 * median(sound.map(\.value)),
              let clap = sound.first(where: { $0.value >= loudest / 2 })?.time else { throw Failure.noClapHeard }

        // The clap in the picture: the biggest movement from a little before the sound to a
        // second after it (a picture can be up to ~1 s late, or slightly early).
        let window = motion.indices.filter { motion[$0].time >= clap - 0.15 && motion[$0].time <= clap + 1.0 }
        guard let peak = window.max(by: { motion[$0].value < motion[$1].value }),
              motion[peak].value > 3 * max(median(motion.map(\.value)), 1e-9) else { throw Failure.noClapSeen }
        // The hands meet between the peak picture and the next one, where movement has dropped.
        let meet: Double
        if peak + 1 < motion.count {
            meet = (motion[peak].time + motion[peak + 1].time) / 2
        } else {
            meet = motion[peak].time
        }
        return meet - clap
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
