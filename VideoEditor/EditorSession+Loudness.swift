import Foundation
import EditorCore

/// "Make YouTube-ready" (AUD-006): the export brings the mix to a loudness target (−14 LUFS by
/// default, YouTube's), keeping peaks under −1.5 dBFS. On by default; switched in the Export
/// popover, the target set in Settings.
extension EditorSession {
    /// The loudness the export aims for, in LUFS.
    static var loudnessTarget: Double {
        get { UserDefaults.standard.object(forKey: "LoudnessTarget") as? Double ?? -14 }
        set { UserDefaults.standard.set(newValue, forKey: "LoudnessTarget") }
    }

    /// Whether the export is made YouTube-ready.
    var youTubeLoudness: Bool {
        // (also set by the toolbar meter and the Export popover)
        UserDefaults.standard.object(forKey: "YouTubeLoudness") as? Bool ?? true
    }
}

/// "Even out scenes" (AUD-005): measures each scene's loudness from its recording (or the
/// recording's Studio Sound copy) and sets scene volumes so every scene is about as loud as
/// the middle one. One undoable edit; the volumes show in the scene inspector as usual.
extension EditorSession {
    func evenOutScenes() {
        guard !levellingScenes, let packageURL else { return }
        levellingScenes = true
        let video = self.video, resolved = self.resolved, project = self.project
        // Which file to measure per recording: the cleaned copy if there is one.
        let copies = VoiceProcessor.readyCopies(project: project, package: packageURL, used: resolved.usedSources)
        var files: [SourceID: URL] = [:]
        for id in Set(video.spine.map(\.source)) {
            guard let source = project.source(id), !source.isBlank, source.kind != .image else { continue }
            if let url = copies[id] ?? MediaFiles.url(for: source, package: packageURL) { files[id] = url }
        }
        startJob { [weak self] in
            defer { self?.levellingScenes = false }
            var steps: [SourceID: [Double]] = [:]
            for (id, url) in files {
                guard let analyzer = try? await LoudnessCheck.measureFile(url) else { continue }
                steps[id] = analyzer.allSteps
            }
            guard let self else { return }
            // Every scene: its pieces (muted ones don't count and stay muted).
            let starts = [0] + resolved.sceneStarts
            let scenes = starts.map { video.scene(containing: $0) }
            let loudness: [Double?] = scenes.map { range in
                guard let first = range.first, let s = steps[video.spine[first].source] else { return nil }
                let heard = range.filter { (video.spine[$0].volume ?? 1) > 0 }.map { video.spine[$0].range }
                return SceneLevels.loudness(steps: s, ranges: heard)
            }
            let volumes = SceneLevels.volumes(loudness: loudness)
            var ops: [EditOperation] = []
            var changed: [String] = []
            for (n, (range, v)) in zip(scenes, volumes).enumerated() {
                guard let v, let first = range.first else { continue }
                let pieces = range.map { video.spine[$0] }
                if pieces.allSatisfy({ ($0.volume ?? 1) == (v == 1 ? 1 : v) }) { continue }   // already there
                if pieces.contains(where: { $0.volume == 0 }) {
                    // Keep muted stretches muted: set only the pieces you hear.
                    for i in range where (video.spine[i].volume ?? 1) > 0 {
                        ops.append(.setRangeVolume(self.videoID, resolved.segments[i].timeline, v))
                    }
                } else {
                    ops.append(.setSceneVolume(self.videoID, video.spine[first].id, v))
                }
                changed.append("Scene \(n + 1) \(Int((v * 100).rounded()))%")
            }
            if ops.isEmpty {
                self.notice = ("Scenes are already even", "Every scene is within half a decibel of the others, or too quiet to measure.")
            } else {
                self.perform(ops, label: "Even out scenes")
                self.notice = ("Scenes evened out", changed.joined(separator: ", ") + ". Undo puts them back.")
            }
        }
    }
}
