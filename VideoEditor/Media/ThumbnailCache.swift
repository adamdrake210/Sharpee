import AppKit
import AVFoundation
import EditorCore

/// Small frames for the timeline's filmstrip, made on demand with `AVAssetImageGenerator`
/// and kept in memory.
///
/// Frames sit on a grid in *source* time whose spacing (`quantum`) depends on the zoom: at
/// least one tile wide, so zooming out doesn't ask for thousands of frames. The timeline asks
/// for what it's about to draw; anything not ready yet is queued and `onChange` fires when it
/// arrives. The newest requests are made first, so after scrolling, what's on screen wins.
@MainActor
final class ThumbnailCache {
    struct Key: Hashable {
        let source: SourceID
        let quantum: Double
        let index: Int
    }

    /// Called (on the main thread) when new frames are ready.
    var onChange: (() -> Void)?

    private var images: [Key: NSImage] = [:]
    private var order: [Key] = []              // oldest first, for trimming the cache
    private var queue: [(key: Key, url: URL, time: Double)] = []
    private var queued: Set<Key> = []
    private var running = 0
    private var generators: [SourceID: AVAssetImageGenerator] = [:]
    private var failed: Set<SourceID> = []

    /// Pixel height of the frames (the tile height on a Retina screen).
    var frameHeight: CGFloat = 96

    private static let maxImages = 1500
    private static let maxQueue = 300
    private static let concurrency = 2

    /// Grid spacing (seconds) for tiles that cover `tileSeconds` each.
    static func quantum(forTileSeconds s: Double) -> Double {
        [0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 >= s } ?? 1200
    }

    /// The frame for a source time, or nil (and a request) if it isn't ready yet.
    func image(source: SourceID, url: URL, time: Double, quantum: Double) -> NSImage? {
        guard !failed.contains(source) else { return nil }
        let key = Key(source: source, quantum: quantum, index: Int(max(0, time) / quantum))
        if let image = images[key] { return image }
        if !queued.contains(key) {
            queued.insert(key)
            queue.append((key, url, (Double(key.index) + 0.5) * quantum))
            if queue.count > Self.maxQueue {
                let dropped = queue.removeFirst()          // the oldest request: probably off screen now
                queued.remove(dropped.key)
            }
            startNext()
        }
        return nil
    }

    private func startNext() {
        while running < Self.concurrency, let job = queue.popLast() {
            running += 1
            let generator = generator(for: job.key.source, url: job.url)
            let tolerance = CMTime(seconds: job.key.quantum / 2, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let time = CMTime(seconds: job.time, preferredTimescale: 600)
            let key = job.key
            // The callback comes on a background queue; hop back to the main thread.
            // (A frame that doesn't exist, e.g. past the end, just keeps the placeholder.)
            generator.generateCGImageAsynchronously(for: time) { [weak self] cgImage, _, _ in
                Task { @MainActor in self?.finish(key, cgImage) }
            }
        }
    }

    private func finish(_ key: Key, _ cgImage: CGImage?) {
        running -= 1
        queued.remove(key)
        if let cgImage {
            images[key] = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            order.append(key)
            if order.count > Self.maxImages {
                let old = order.removeFirst()
                images[old] = nil
            }
            onChange?()
        }
        startNext()
    }

    private func generator(for source: SourceID, url: URL) -> AVAssetImageGenerator {
        if let g = generators[source] { return g }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true          // iPhone clips are stored rotated
        g.maximumSize = CGSize(width: frameHeight * 3, height: frameHeight)
        generators[source] = g
        return g
    }
}
