import Foundation

/// A branded end card for Shorts: a coloured screen for a few seconds with the channel's name
/// and website, e.g. red with "Czech Learner" and "czech-learner.com". Added at the end of
/// every new Short (and on request to any video). The app draws it as an image at the video's
/// size; this is what it shows.
public struct EndCard: Codable, Sendable, Hashable {
    public var enabled = true
    /// Background colour as "#RRGGBB".
    public var background = "#EA3323"
    public var title = "Czech Learner"
    public var subtitle = "czech-learner.com"
    /// Font family; the system font is used if it isn't installed.
    public var font = "Manrope"
    /// Text sizes in pixels on a frame whose shorter side is 1080.
    public var titleSize = 104.0
    public var subtitleSize = 50.0
    public var seconds = 5.0

    public init() {}

    /// Identifies the picture: a different card (or frame size) is a different image file.
    public func fileName(width: Int, height: Int) -> String {
        let key = "\(background)|\(title)|\(subtitle)|\(font)|\(titleSize)|\(subtitleSize)|\(width)x\(height)"
        // A small stable hash (FNV-1a), so the name doesn't change between launches.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return "endcard-\(String(hash, radix: 16)).png"
    }

    /// The edit that puts the card (an image source, already drawn) at the end of a video as
    /// its own scene. `videoDuration` is the video's length before the card.
    public func operations(video: VideoID, image: SourceMedia, project: Project, videoDuration: Double) -> [EditOperation] {
        var ops: [EditOperation] = []
        if project.source(image.id) == nil, !project.sources.contains(where: { $0.location.path == image.location.path }) {
            ops.append(.addSource(image))
        }
        let source = project.sources.first { $0.location.path == image.location.path }?.id ?? image.id
        ops.append(.insertScene(video, Segment(source: source, range: TimeRange(0, seconds)), at: videoDuration))
        return ops
    }
}
