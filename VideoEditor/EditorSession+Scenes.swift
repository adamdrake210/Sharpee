import Foundation
import EditorCore

/// Scene settings: volume, background blur, Ken Burns (zoom is in EditorSession+Zoom.swift),
/// and fixing a recording's sync. Each is one undoable edit.
extension EditorSession {
    /// The scene under the playhead (the last scene when the playhead is at the very end).
    var sceneAtPlayhead: ResolvedVideo.PlacedSegment? {
        resolved.segment(at: playhead)       // (the last scene at the very end)
    }

    /// The sound level of the whole scene containing `segment` (0…1).
    func setSceneVolume(_ segment: SegmentID, _ volume: Double) {
        perform(.setSceneVolume(videoID, segment, volume),
                label: volume == 0 ? "Mute scene" : "Scene volume \(Int((volume * 100).rounded()))%")
    }

    /// Background blur (FX-001) on the scene containing `segment` (nil = none). One undoable edit.
    func setSceneBlur(_ segment: SegmentID, _ blur: Blur?) {
        perform(.setSceneBlur(videoID, segment, blur), label: blur == nil ? "Remove background blur" : "Blur background")
    }

    /// Background blur on every camera scene (nil = take it off every scene). One undoable edit.
    func setAllScenesBlur(_ blur: Blur?) {
        perform(.setAllScenesBlur(videoID, blur), label: blur == nil ? "Remove blur from all scenes" : "Blur all scenes")
    }

    /// The Ken Burns animation of the whole scene containing `segment` (nil = none).
    func setKenBurns(_ segment: SegmentID, _ kenBurns: KenBurns?) {
        perform(.setKenBurns(videoID, segment, kenBurns), label: kenBurns == nil ? "Remove Ken Burns" : "Ken Burns")
    }
}

/// "Fix sync" for a recording already made: when the sound runs ahead of the picture (lips
/// move after the words), the picture is played a little earlier. Takes recorded with an
/// iPhone as the camera before the recorder's clap check existed need this (about 0.35 s).
/// Nothing in the file changes and the sound stays put, so the transcript and cuts still fit.
extension EditorSession {
    /// Sets how late a recording's picture is (nil or 0 = in sync). One undoable edit.
    func setPictureDelay(_ source: SourceID, _ delay: Double?) {
        perform(.setPictureDelay(source, delay), label: delay == nil || delay == 0 ? "Undo sync fix" : "Fix sync")
    }

    /// The delay the recorder's clap check measured, for a one-click fix (the biggest if
    /// several cameras were checked; nil if none were).
    static var measuredPictureDelay: Double? {
        let delays = UserDefaults.app.dictionary(forKey: "RecorderPictureDelays") as? [String: Double] ?? [:]
        return delays.values.filter { $0 > 0.01 }.max()
    }
}
