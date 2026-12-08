import AVFoundation
import CoreImage
import EditorCore

/// Colour adjustment of scenes (FX-002): set by hand in the scene inspector, or measured with
/// Neutralise. Each change is one undoable edit.
extension EditorSession {
    /// The colour of the whole scene containing `segment` (nil = none).
    func setSceneColor(_ segment: SegmentID, _ color: ColorAdjust?, label: String = "Colour") {
        perform(.setSceneColor(videoID, segment, color), label: label)
    }

    /// The same colour on every scene of a recording (nil source = every recording).
    func setRecordingColor(_ source: SourceID?, _ color: ColorAdjust?) {
        perform(.setRecordingColor(videoID, source, color),
                label: color == nil ? "Reset colour of all scenes" : "Colour for the whole recording")
    }

    /// Neutralise: measures the average colour of a few frames across the scene and sets a
    /// white balance and exposure that make it neutral, keeping its contrast and saturation.
    /// Measuring takes a moment (it reads frames from the file), so it runs in the background;
    /// the result is one undoable edit.
    func neutraliseScene(_ segment: SegmentID) {
        Task { await neutralise(segment) }
    }

    /// Neutralise, waiting for the measurement: the colour it set, or nil if it couldn't
    /// (no picture, file missing or unreadable, or already measuring).
    @discardableResult
    func neutralise(_ segment: SegmentID) async -> ColorAdjust? {
        guard let pieces = scenePieces(segment), let key = pieces.first?.id, !neutralising.contains(key),
              let source = project.source(pieces[0].source), !source.isBlank, source.kind != .audio,
              let url = MediaFiles.url(for: source, package: packageURL) else { return nil }
        // Five moments spread over the scene's footage (times in the recording).
        let total = pieces.reduce(0) { $0 + $1.range.duration }
        let times: [Double] = (0..<5).compactMap { n in
            var at = total * (Double(n) + 0.5) / 5
            for piece in pieces {
                if at < piece.range.duration { return piece.range.start + at }
                at -= piece.range.duration
            }
            return nil
        }
        let isImage = source.kind == .image
        let kept = pieces[0].color ?? ColorAdjust()
        neutralising.insert(key)
        let average = await MediaFiles.averageColour(url, isImage: isImage, at: times)
        neutralising.remove(key)
        guard let average else { lastError = "Couldn't read the picture of this scene to measure its colour."; return nil }
        var fix = ColorAdjust.neutralising(averageRed: average.red, green: average.green, blue: average.blue)
        fix.contrast = kept.contrast
        fix.saturation = kept.saturation
        // The scene may have changed meanwhile (split, cut): set it on whatever piece is left.
        guard let piece = pieces.first(where: { p in video.spine.contains { $0.id == p.id } }) else { return nil }
        setSceneColor(piece.id, fix, label: "Neutralise colour")
        return fix
    }
}

extension EditorSession {
    /// Whether Neutralise is measuring the scene containing `segment`.
    func isNeutralising(_ segment: SegmentID) -> Bool {
        guard !neutralising.isEmpty, let first = scenePieces(segment)?.first else { return false }
        return neutralising.contains(first.id)
    }

    /// The pieces of the scene containing `segment`, in order.
    private func scenePieces(_ segment: SegmentID) -> [Segment]? {
        guard let i = video.spine.firstIndex(where: { $0.id == segment }) else { return nil }
        return video.scene(containing: i).map { video.spine[$0] }
    }
}

extension MediaFiles {
    /// The average colour (linear light, 0…1) of a video's frames at `times` (seconds in the
    /// file), or of an image; nil if nothing could be read.
    static func averageColour(_ url: URL, isImage: Bool, at times: [Double]) async -> (red: Double, green: Double, blue: Double)? {
        var images: [CGImage] = []
        if isImage {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                images.append(image)
            }
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            // Small frames are plenty for an average, and much quicker to read.
            generator.maximumSize = CGSize(width: 256, height: 256)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            for t in times {
                if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { images.append(image) }
            }
        }
        guard !images.isEmpty else { return nil }
        // Core Image averages the pixels (CIAreaAverage) in its linear working space; reading the
        // one-pixel result as floats in linear sRGB gives linear values, as the compositor uses.
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        var sum = (red: 0.0, green: 0.0, blue: 0.0)
        for image in images {
            let ci = CIImage(cgImage: image)
            let average = ci.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: ci.extent)])
            var pixel = [Float](repeating: 0, count: 4)
            context.render(average, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: linear)
            sum.red += Double(pixel[0]); sum.green += Double(pixel[1]); sum.blue += Double(pixel[2])
        }
        let n = Double(images.count)
        return (sum.red / n, sum.green / n, sum.blue / n)
    }
}
