import AppKit
import AVFoundation
import ImageIO
import Observation

/// Small preview frames for the project's media in the sidebar grid (the library makes its own
/// in `MediaLibrary`, with the same helpers below). Made once per file, kept while the app runs.
@MainActor @Observable
final class MediaThumbnails {
    static let shared = MediaThumbnails()

    /// file → its thumbnail, filled in as they're made.
    private(set) var images: [URL: NSImage] = [:]
    /// Files already asked for (made, being made, or unreadable), so each is read only once.
    @ObservationIgnored private var asked: Set<URL> = []

    /// file → its length in seconds (videos and sounds).
    private(set) var lengths: [URL: Double] = [:]

    /// Makes the thumbnail for a file (and finds a video's or sound's length) if it hasn't
    /// been asked for yet.
    func load(_ url: URL, isVideo: Bool) async {
        guard asked.insert(url).inserted else { return }
        guard isVideo else {
            if let image = Self.imageThumbnail(of: url).image { images[url] = image }
            return
        }
        let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        if seconds.isFinite, seconds > 0 { lengths[url] = seconds }
        // (A sound-only file has no picture: no thumbnail, just the length.)
        if let image = await Self.videoFrame(of: url, seconds: seconds) { images[url] = image }
    }

    /// A small copy of a photo, and its size ("1920×1080"). ImageIO makes the thumbnail
    /// without decoding the whole photo.
    nonisolated static func imageThumbnail(of url: URL) -> (image: NSImage?, size: String?) {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options) else { return (nil, nil) }
        var size: String?
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            size = "\(w)×\(h)"
        }
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), size)
    }

    /// A frame a little way into a video (first frames are often black), small enough to be
    /// quick but sharp in the grid.
    nonisolated static func videoFrame(of url: URL, seconds: Double? = nil) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let length: Double
        if let seconds { length = seconds } else { length = (try? await asset.load(.duration).seconds) ?? 0 }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        let at = CMTime(seconds: min(1, max(0, length) / 2), preferredTimescale: 600)
        guard let (cg, _) = try? await generator.image(at: at) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
