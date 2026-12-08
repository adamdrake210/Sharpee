import AppKit
import EditorCore

/// Moving layers forward and back in the stack (QUICK-010): ⌘] / ⌘[ one step, ⇧⌘] / ⇧⌘[ to
/// the front or back, and right-click ▸ Move Forward / Move Back on an item (timeline or
/// preview) or a layer's name. Layers run back to front; a layer further forward is drawn
/// over the ones behind it, text and pictures alike.
extension EditorSession {
    /// ⌘] / ⌘[ (and ⇧⌘] / ⇧⌘[): move the selected item's layer forward or back, so e.g. an
    /// image goes behind the captions (QUICK-010). Beeps when there's nothing to move.
    func moveSelectedLayer(_ move: EditOperation.StackMove) {
        guard let layer = selectedItem?.layer, canMoveLayer(layer.id, move) else { NSSound.beep(); return }
        moveLayer(layer.id, move)
    }

    /// Moves a layer forward or back in the stack (right-click ▸ Move Forward…).
    func moveLayer(_ id: LayerID, _ move: EditOperation.StackMove) {
        guard canMoveLayer(id, move) else { return }
        let label = switch move {
        case .forward: "Move forward"
        case .backward: "Move back"
        case .toFront: "Bring to front"
        case .toBack: "Send to back"
        }
        perform(.moveLayer(videoID, id, move), label: label)
    }

    /// Whether the layer can go that way (it isn't already at the front or back).
    func canMoveLayer(_ id: LayerID, _ move: EditOperation.StackMove) -> Bool {
        guard let (from, to) = video.stackMove(id, move) else { return false }
        return from != to
    }
}
