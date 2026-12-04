import Foundation
import EditorCore

/// Small helpers the timeline needs on the session: jumping the playhead between cuts and
/// gaps (⌥← / ⌥→ and the header counter; `timelineCutsAndGaps` is cached in EditorSession).
extension EditorSession {
    /// Every place ⌥← / ⌥→ stops: each cut, and the start of each gap. Sorted.
    var timelineStops: [Double] {
        let (cuts, gaps) = timelineCutsAndGaps
        return (cuts + gaps.map(\.start)).sorted()
    }

    /// ⌥→ / clicking the counter: the next cut or gap after the playhead (wraps to the first).
    func jumpToNextCutOrGap() {
        let stops = timelineStops
        guard let first = stops.first else { return }
        seek(to: stops.first { $0 > playhead + 0.01 } ?? first)
    }

    /// ⌥←: the previous cut or gap before the playhead (wraps to the last).
    func jumpToPreviousCutOrGap() {
        let stops = timelineStops
        guard let last = stops.last else { return }
        seek(to: stops.last { $0 < playhead - 0.01 } ?? last)
    }

    /// The timeline span of the selected words, if words are selected (handoff §6.2).
    var selectedWordSpan: TimeRange? {
        guard case .words(let a, let b) = selection,
              let ra = resolved.wordTimes[a], let rb = resolved.wordTimes[b] else { return nil }
        return TimeRange(min(ra.start, rb.start), max(ra.end, rb.end))
    }

    /// The selected timeline range, if a range is selected.
    var selectedRange: TimeRange? {
        if case .range(let r) = selection { return r }
        return nil
    }

    /// Trims a clip (spine segment) to a new stretch of its recording. One undo step.
    func trimSegment(_ id: SegmentID, to range: TimeRange) {
        perform(.trimSegment(videoID, id, range), label: "Trim clip")
    }

    /// The timeline span of a selected gap.
    var selectedGapSpan: TimeRange? {
        guard case .gap(let word) = selection, let w = resolved.wordTimes[word] else { return nil }
        return timelineCutsAndGaps.gaps.first { abs($0.start - w.end) < 0.001 }
    }
}

// MARK: - Adding and deleting layers (right-click a layer's name in the timeline)

extension EditorSession {
    /// The kinds of layer that can be added from the timeline, with their menu names, in
    /// menu order. (Animated text has nothing that can be put on it yet, so it's left out.)
    static let addableLayers: [(kind: LayerKind, name: String)] = [
        (.title, "Titles"), (.caption, "Captions"), (.image, "Images"), (.video, "Video overlays"),
        (.screen, "Screen"), (.sound, "Sounds"), (.music, "Music"),
    ]

    /// Adds an empty layer: at the front of the picture for visual layers, below the others
    /// for sound and music. Anything added later of that kind can go on it.
    func addLayer(_ kind: LayerKind) {
        let name = Self.addableLayers.first { $0.kind == kind }?.name ?? Self.newLayerName(kind)
        perform(.addLayer(videoID, Layer(name: name, kind: kind)), label: "Add layer")
    }

    /// Renames a layer (blank names and no change are ignored).
    func renameLayer(_ id: LayerID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let layer = video.layer(id), layer.name != clean else { return }
        perform(.renameLayer(videoID, id, clean), label: "Rename layer")
    }

    /// Deletes a layer and everything on it (one undo step).
    func deleteLayer(_ id: LayerID) {
        guard let layer = video.layer(id) else { return }
        let ids = Set(layer.items.map(\.id))
        switch selection {
        case .item(let i) where ids.contains(i): selection = .none
        case .items(let s, let scenes): if !s.isDisjoint(with: ids) { selection = .items(s.subtracting(ids), scenes: scenes) }
        default: break
        }
        perform(.deleteLayer(videoID, id), label: "Delete layer \"\(layer.name)\"")
    }
}
