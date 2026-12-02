import Foundation
import EditorCore

/// Where the transcript's words come from (TranscriptLayer.swift in EditorCore): the scenes'
/// own sound, or a voiceover on a sound layer. Chosen in the transcript header's "Words from"
/// menu. With a voiceover chosen, deleting words cuts the voiceover there, not the scenes.
extension EditorSession {
    /// The layer whose words the transcript shows, or nil for the scenes' own sound.
    var transcriptLayer: Layer? { video.transcriptLayer.flatMap { video.layer($0) } }

    /// Sound layers with something the transcriber listens to (a recorded voiceover, not
    /// library music), so their words could be shown instead.
    var transcriptLayerChoices: [Layer] {
        video.layers.filter { layer in
            layer.kind == .sound && layer.items.contains { item in
                guard case .media(let id, _) = item.content, let source = project.source(id) else { return false }
                return source.kind != .image && !MediaLibrary.contains(source.location.path)
            }
        }
    }

    /// Shows the words of `layer` in the transcript (nil: the scenes' own words).
    func setTranscriptLayer(_ layer: Layer?) {
        selection = .none
        perform(.setTranscriptLayer(videoID, layer?.id),
                label: layer.map { "Transcript from \($0.name)" } ?? "Transcript from the video")
    }

    /// Every scene's own sound is off.
    var videoSoundMuted: Bool { !video.spine.isEmpty && video.spine.allSatisfy { ($0.volume ?? 1) == 0 } }

    /// Mutes the scenes' own sound everywhere (or brings it back to 100%), e.g. so only the
    /// voiceover is heard. Sounds on layers keep their level.
    func setVideoSoundMuted(_ muted: Bool) {
        guard resolved.duration > 0 else { return }
        perform(.setRangeVolume(videoID, TimeRange(0, resolved.duration), muted ? 0 : nil),
                label: muted ? "Mute the video's sound" : "Unmute the video's sound")
    }

    /// Delete with words selected in a voiceover's transcript: cuts those words out of the
    /// voiceover, leaving a silence there; the scenes stay as they are.
    func cutTranscriptLayerWords(from a: WordID, through b: WordID) {
        guard let layer = transcriptLayer, let range = transcriptLayerTimes(from: a, through: b) else { return }
        let ops = resolved.cutLayer(layer.id, range: range)
        guard !ops.isEmpty else { return }
        perform(ops, label: "Cut words from \(layer.name)")
    }

    /// The selected voiceover words as a stretch of the timeline (start of the first to end of
    /// the last), when the transcript shows a voiceover.
    var selectedLayerTimeRange: TimeRange? {
        guard transcriptLayer != nil, case .words(let a, let b) = selection else { return nil }
        return transcriptLayerTimes(from: a, through: b)
    }

    /// Where the voiceover words `a`…`b` (either order) play on the timeline.
    private func transcriptLayerTimes(from a: WordID, through b: WordID) -> TimeRange? {
        var times: [TimeRange] = []
        var inside = false
        for token in scriptTokens {
            guard case .word(let id, _, let time) = token else { continue }
            let isEnd = id == a || id == b
            if isEnd || inside { times.append(time) }
            if isEnd && (inside || a == b) { break }
            if isEnd { inside = true }
        }
        guard let start = times.map(\.start).min(), let end = times.map(\.end).max() else { return nil }
        return TimeRange(start, end)
    }
}
