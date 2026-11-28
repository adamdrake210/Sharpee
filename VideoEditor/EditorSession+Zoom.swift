import Foundation
import EditorCore

/// Zooming a scene (QUICK-006): right-click a scene on the timeline ▸ Zoom, or Z for the scene
/// under the playhead. The default (111%, eased in over 0.4 s) is set in Settings.
extension EditorSession {
    /// The zoom Z and the menu's first item give. Stored in the app's preferences.
    static var defaultZoom: Zoom {
        get {
            let d = UserDefaults.standard
            return Zoom(amount: d.object(forKey: "ZoomAmount") as? Double ?? 1.11,
                        easeSeconds: d.object(forKey: "ZoomEase") as? Double ?? 0.4)
        }
        set {
            UserDefaults.standard.set(newValue.amount, forKey: "ZoomAmount")
            UserDefaults.standard.set(newValue.easeSeconds, forKey: "ZoomEase")
        }
    }

    /// The scene piece at a timeline time (the last one at the very end).
    func scenePiece(at t: Double) -> ResolvedVideo.PlacedSegment? {
        resolved.segment(at: t) ?? (t >= resolved.duration ? resolved.segments.last : nil)
    }

    /// Zooms the whole scene containing `segment` (nil removes the zoom). One undoable edit.
    func setSceneZoom(_ segment: SegmentID, _ zoom: Zoom?) {
        let label = zoom.map { "Zoom \(Int(($0.amount * 100).rounded()))%" } ?? "Remove zoom"
        perform(.setSceneZoom(videoID, segment, zoom), label: label)
    }

    /// Z: the default zoom on the scene under the playhead, or off again if it's zoomed.
    func toggleZoomAtPlayhead() {
        guard let placed = sceneAtPlayhead else { return }
        setSceneZoom(placed.segment.id, placed.segment.zoom == nil ? Self.defaultZoom : nil)
    }

    /// "111%" or "111% · punch-in".
    static func zoomName(_ amount: Double, ease: Double? = nil) -> String {
        "\(Int((amount * 100).rounded()))%" + (ease == 0 ? " · punch-in" : "")
    }
}
