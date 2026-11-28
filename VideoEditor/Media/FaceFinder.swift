import AVFoundation
import Vision
import EditorCore

/// Finds where the speaker's face is across a recording (SHORT-004), so a vertical Short's crop
/// can follow it. Runs once per recording in the background and caches the result in the
/// project (`cache/faces/<source>-v1.json`).
///
/// A small picture is taken every quarter of a second (AVAssetImageGenerator, 640 px, which is
/// plenty to find a face) and Vision's face detector looks at it. The biggest face is the
/// speaker. `FaceTrack.smoothed` then turns the raw positions into a calm path.
nonisolated enum FaceFinder {
    static let interval = 0.25

    static func cacheURL(package: URL, source: SourceID) -> URL {
        package.appending(path: "cache/faces/\(source)-v\(FaceTrack.currentVersion).json")
    }

    /// The cached path, if it's been found before.
    static func cached(package: URL, source: SourceID) -> FaceTrack? {
        guard let data = try? Data(contentsOf: cacheURL(package: package, source: source)),
              let track = try? JSONDecoder().decode(FaceTrack.self, from: data),
              track.version == FaceTrack.currentVersion else { return nil }
        return track
    }

    /// Looks at the whole recording and saves the path. `progress` gets 0…1.
    @concurrent
    static func find(mediaURL: URL, package: URL, source: SourceID,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> FaceTrack {
        let asset = AVURLAsset(url: mediaURL)
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true        // the picture as it's shown
        generator.maximumSize = CGSize(width: 640, height: 640)
        // A frame near each time is fine (much faster than the exact frame).
        generator.requestedTimeToleranceBefore = CMTime(seconds: interval / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: interval / 2, preferredTimescale: 600)

        let count = max(1, Int(duration / interval))
        let times = (0..<count).map { CMTime(seconds: Double($0) * interval, preferredTimescale: 600) }
        var raw = [Double?](repeating: nil, count: count)
        var done = 0
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            let i = Int((result.requestedTime.seconds / interval).rounded())
            if let image = try? result.image, raw.indices.contains(i) { raw[i] = faceCentre(in: image) }
            done += 1
            if done % 20 == 0 { progress(Double(done) / Double(count)) }
        }
        let track = FaceTrack.smoothed(raw, interval: interval)
        let url = cacheURL(package: package, source: source)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(track).write(to: url, options: .atomic)
        return track
    }

    /// The centre of the biggest face across the picture (0…1 from the left), or nil.
    static func faceCentre(in image: CGImage) -> Double? {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        // Vision's boxes are 0…1 with the origin at the bottom-left; x is the same either way.
        let biggest = (request.results ?? []).max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        return biggest.map { Double($0.boundingBox.midX) }
    }
}
