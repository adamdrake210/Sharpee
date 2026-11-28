import Foundation
import EditorCore

/// Sound levels for part of a clip and for items on layers (AUD-001). A whole scene's level is
/// in the scene inspector (`setSceneVolume`).
extension EditorSession {
    /// The levels offered in the menus.
    static let volumeChoices = [0.0, 0.25, 0.5, 0.75, 1.0, 1.5, 2.0]

    /// The stretch of the timeline the selection covers: a stretch dragged out on the scene
    /// row, or the selected words (start of the first to end of the last).
    var selectedTimeRange: TimeRange? {
        switch selection {
        case .range(let r): return r.duration > 0.01 ? r : nil
        case .words:
            guard let (a, b) = selectedWordRange, let s = resolved.wordTimes[a]?.start, let e = resolved.wordTimes[b]?.end
            else { return nil }
            return TimeRange(s, e)
        default: return nil
        }
    }

    var canSetSelectionVolume: Bool { selectedTimeRange != nil }

    /// Mutes the selected stretch (or sets its level), without cutting or splitting scenes.
    /// The selection stays, so the level can be changed again straight away.
    func setSelectionVolume(_ volume: Double) {
        guard let range = selectedTimeRange else { return }
        perform(.setRangeVolume(videoID, range, volume), label: Self.volumeLabel(volume, what: "selection"))
    }

    /// The level of a sound, music or video item on a layer.
    func setItemVolume(_ id: ItemID, _ volume: Double) {
        guard var item = video.item(id)?.item else { return }
        item.volume = abs(volume - 1) < 0.005 ? nil : min(Segment.maxVolume, max(0, volume))
        updateItem(item, label: Self.volumeLabel(volume, what: item.label))
    }

    static func volumeLabel(_ volume: Double, what: String) -> String {
        switch volume {
        case 0: "Mute \(what)"
        case 1: "Unmute \(what)"
        default: "Volume \(Int((volume * 100).rounded()))% (\(what))"
        }
    }

    /// "Mute", "25%", … "100%" for the menus.
    static func volumeTitle(_ volume: Double) -> String {
        volume == 0 ? "Mute" : volume == 1 ? "100% (normal)" : "\(Int((volume * 100).rounded()))%"
    }
}
