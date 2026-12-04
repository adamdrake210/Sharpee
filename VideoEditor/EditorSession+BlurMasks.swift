import Foundation
import EditorCore

/// Background blur's prepared outlines (FX-001, part 2): every recording with a blurred scene
/// in any video gets its masks made once, in the background (a job, one recording at a
/// time), and saved in the project (`MaskStore`). Until they're ready, the person is found
/// live and the preview shows "Blur · draft quality".
extension EditorSession {
    /// Recordings with a blurred scene, or a blurred video on a layer, in any of the project's videos.
    private var blurredSources: [SourceID] {
        var ids: [SourceID] = []
        for video in project.videos {
            for id in Self.blurredSources(in: video) where !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// The recordings `video` shows blurred: its blurred scenes' and its blurred layer videos'.
    static func blurredSources(in video: Video) -> [SourceID] {
        var ids = video.spine.filter { $0.blur != nil }.map(\.source)
        for layer in video.layers {
            for item in layer.items where item.blur != nil {
                if case .media(let id, _) = item.content { ids.append(id) }
            }
        }
        return ids
    }

    /// Whether this video shows a blur whose prepared outline isn't ready yet.
    var blurIsDraft: Bool {
        Self.blurredSources(in: video).contains { blurMasks[$0] == nil }
    }

    /// Whether this video has a blurred scene or layer video whose outline is still being made
    /// (or waiting its turn). Export waits for it, so the final video always has the sharp
    /// edges. A recording whose outline couldn't be made doesn't hold export up: it's exported
    /// with live blur.
    var blurStillPreparing: Bool {
        Self.blurredSources(in: video).contains { blurMasks[$0] == nil && !failedMasks.contains($0) }
    }

    /// Opens finished mask files, and starts making the next missing one.
    func prepareBlurMasks() {
        guard let packageURL else { return }
        let needed = blurredSources
        for id in needed where blurMasks[id] == nil {
            if let store = MaskStore.open(package: packageURL, source: id) { blurMasks[id] = store }
        }
        guard makingMasks.isEmpty,
              let id = needed.first(where: { blurMasks[$0] == nil && !failedMasks.contains($0) }),
              let source = project.source(id),
              let media = MediaFiles.url(for: source, package: packageURL) else { return }
        makingMasks[id] = 0
        startJob { [weak self] in
            do {
                try await MaskStore.make(mediaURL: media, package: packageURL, source: id) { p in
                    Task { @MainActor in if self?.makingMasks[id] != nil { self?.makingMasks[id] = p } }
                }
                self?.blurMasks[id] = MaskStore.open(package: packageURL, source: id)
            } catch {
                self?.failedMasks.insert(id)
                self?.lastError = "Couldn't prepare the background blur for \(source.name): \(error.localizedDescription)"
            }
            guard let self else { return }
            self.makingMasks[id] = nil
            // Use the sharp outlines, then do the next recording.
            self.playback?.masks = self.blurMasks
            self.playback?.update(resolved: self.resolved, project: self.project, package: self.packageURL, playhead: self.playhead)
            self.prepareBlurMasks()
        }
    }
}
