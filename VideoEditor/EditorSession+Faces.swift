import Foundation
import EditorCore

/// Following the speaker's face in vertical Shorts (SHORT-004). Every recording used in a
/// video that follows faces gets its face path found once, in the background (a job), and
/// cached in the project. Until it's ready, the Short is centre-cropped.
extension EditorSession {
    /// Loads cached face paths, and starts finding the next missing one (one at a time).
    func prepareFaceTracks() {
        guard let packageURL else { return }
        // Recordings with a picture, used by any video that follows faces.
        var needed: [SourceMedia] = []
        for video in project.videos where video.followsFace {
            for segment in video.spine {
                guard let source = project.source(segment.source), !source.isBlank,
                      source.kind != .audio, source.kind != .image, !needed.contains(where: { $0.id == source.id }),
                      // Footage filmed upright fills a Short already: no face to follow sideways.
                      !source.isPortrait else { continue }
                needed.append(source)
            }
        }
        for source in needed where faceTracks[source.id] == nil {
            if let cached = FaceFinder.cached(package: packageURL, source: source.id) { faceTracks[source.id] = cached }
        }
        guard findingFaces.isEmpty,
              let source = needed.first(where: { faceTracks[$0.id] == nil && !failedFaceTracks.contains($0.id) }),
              let media = MediaFiles.url(for: source, package: packageURL) else { return }
        let id = source.id
        findingFaces[id] = 0
        startJob { [weak self] in
            do {
                let track = try await FaceFinder.find(mediaURL: media, package: packageURL, source: id) { p in
                    Task { @MainActor in if self?.findingFaces[id] != nil { self?.findingFaces[id] = p } }
                }
                self?.faceTracks[id] = track
            } catch {
                self?.failedFaceTracks.insert(id)
            }
            guard let self else { return }
            self.findingFaces[id] = nil
            // Show the Short following the face, then look at the next recording.
            self.playback?.faces = self.faceTracks
            self.playback?.update(resolved: self.resolved, project: self.project, package: self.packageURL, playhead: self.playhead)
            self.prepareFaceTracks()
        }
    }

    /// Scene inspector ▸ Framing: the crop of the scene containing piece `segment`, set by hand
    /// (nil: follow the face again).
    func setSceneCrop(_ segment: SegmentID, _ x: Double?) {
        perform(.setSceneCrop(videoID, segment, x), label: x == nil ? "Follow face" : "Move crop")
    }

    func setFollowFace(_ on: Bool) {
        perform(.setFollowFace(videoID, on), label: on ? "Follow face" : "Centre the crop")
    }

    /// Makes the open video a vertical Short (9:16) or a landscape video (16:9). One undo step.
    func setVertical(_ vertical: Bool) {
        guard vertical != video.canvas.isVertical else { return }
        perform(.setVertical(videoID, vertical), label: vertical ? "Make Short (9:16)" : "Make Landscape (16:9)")
    }

    /// Whether a recording is wider than the open video's frame, so there's a choice of what
    /// part of it to show (phone footage filmed upright already fits a Short exactly).
    func hasRoomToCrop(_ source: SourceMedia) -> Bool {
        guard source.pixelWidth > 0, source.pixelHeight > 0 else { return true }
        let canvas = video.canvas
        return Double(source.pixelWidth) / Double(source.pixelHeight) > Double(canvas.width) / Double(canvas.height) * 1.05
    }
}
