import AppKit
import EditorCore

/// What the transcript's selection popup (QUICK-009) offers beyond the existing actions
/// (title, captions, record screen, combos, Ask AI): zooming the selected words only.
extension EditorSession {
    /// The stretch of timeline the selected words cover, whether they're the scenes' words or
    /// a voiceover's.
    var selectedWordsTime: TimeRange? { selectedTimeRange ?? selectedLayerTimeRange }

    /// Every scene piece playing during the selection is zoomed.
    var selectionIsZoomed: Bool {
        guard let range = selectedWordsTime else { return false }
        let pieces = resolved.segments.filter { $0.timeline.overlaps(range) }
        return !pieces.isEmpty && pieces.allSatisfy { $0.segment.zoom != nil }
    }

    /// Z with words selected (or the popup's Zoom): zooms in only while those words play,
    /// easing in where they start; or takes the zoom off them if they're already zoomed. No
    /// scenes are split (QUICK-003).
    func toggleZoomOnSelection() {
        guard let range = selectedWordsTime else { NSSound.beep(); return }
        let zoomed = selectionIsZoomed
        perform(.setRangeZoom(videoID, range, zoomed ? nil : Self.defaultZoom),
                label: zoomed ? "Remove zoom" : "Zoom \(Self.zoomName(Self.defaultZoom.amount))")
    }

    /// The combos the popup lists: the most used first, then the most recently used.
    func popupCombos(limit: Int = 5) -> [Combo] {
        Array(ComboStore.shared.combos.sorted {
            if $0.useCount != $1.useCount { return $0.useCount > $1.useCount }
            return ($0.lastUsed ?? $0.created) > ($1.lastUsed ?? $1.created)
        }.prefix(limit))
    }
}
