#if DEBUG
import AVFoundation

/// `-testPlayFrames 14,8,~/tmp/frames.txt`: plays from 14 s for 8 s and writes when each new
/// picture actually reached the player, to find where the preview freezes while the sound
/// carries on. Every gap of more than 0.1 s between new pictures is listed with the video time
/// it happened at.
@MainActor
enum PlaybackProbe {
    static func run(_ session: EditorSession, spec: String) async {
        let parts = spec.split(separator: ",", maxSplits: 2).map(String.init)
        guard parts.count == 3, let from = Double(parts[0]), let seconds = Double(parts[1]),
              let engine = session.playback else { return }
        let path = (parts[2] as NSString).expandingTildeInPath
        // Wait for the video to be ready to play.
        for _ in 0..<120 where engine.player.currentItem?.status != .readyToPlay { try? await Task.sleep(for: .seconds(0.5)) }
        guard let item = engine.player.currentItem else { return }
        // A video output hands over each new picture the player shows; asking it often (every
        // 4 ms) tells when each one arrived.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        defer { item.remove(output) }
        var lines: [String] = []
        for round in 1...3 {
            session.seek(to: from)
            try? await Task.sleep(for: .seconds(1.5))
            engine.play(from: from)
            let started = CACurrentMediaTime()
            var last: (wall: Double, video: Double)?
            var frames = 0
            while CACurrentMediaTime() - started < seconds {
                let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
                if output.hasNewPixelBuffer(forItemTime: itemTime),
                   output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) != nil {
                    let wall = CACurrentMediaTime()
                    frames += 1
                    if let last, wall - last.wall > 0.1 {
                        lines.append(String(format: "round %d: no new picture for %.2f s, from video time %.2f to %.2f",
                                            round, wall - last.wall, last.video, itemTime.seconds))
                    }
                    last = (wall, itemTime.seconds)
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            engine.pause()
            lines.append(String(format: "round %d: %d pictures in %.1f s", round, frames, seconds))
        }
        try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
#endif
