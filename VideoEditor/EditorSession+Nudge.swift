import AppKit
import EditorCore

/// Arrow keys move the selected picture (a screen recording, camera bubble, image, title or
/// captions) a little at a time on the video, for exact placing.
extension EditorSession {
    /// How far one arrow press moves it, in output pixels; with ⇧, ten times as far.
    static let nudgePixels = 4.0

    /// The selected items that can be moved on the picture: anything on a layer you can see
    /// (not sounds or music).
    var nudgeableItems: [Item] {
        let ids: [ItemID]
        switch selection {
        case .item(let id): ids = [id]
        case .items(let set, let scenes) where scenes.isEmpty: ids = Array(set)
        default: return []
        }
        return ids.compactMap { id in
            guard let found = video.item(id), !found.layer.kind.isAudio else { return nil }
            return found.item
        }
    }

    /// What to call an item in the undo menu: a recording or image by its file's name.
    private func name(of item: Item) -> String {
        if case .media(let id, _) = item.content, let source = project.source(id) { return source.name }
        return item.label
    }

    /// Moves the selected pictures by `dx`, `dy` arrow presses (right and down are positive).
    /// Presses in quick succession are one undo step. Returns false if nothing could move.
    @discardableResult
    func nudgeSelection(dx: Int, dy: Int, big: Bool) -> Bool {
        let items = nudgeableItems
        guard !items.isEmpty else { return false }
        let step = Self.nudgePixels * (big ? 10 : 1)
        // Positions are fractions of the frame, so a pixel is 1/width across and 1/height down.
        let moveX = Double(dx) * step / Double(max(video.canvas.width, 1))
        let moveY = Double(dy) * step / Double(max(video.canvas.height, 1))
        let ops = items.map { item -> EditOperation in
            var moved = item
            // Never so far that it can't be found again.
            moved.transform.x = min(max(item.transform.x + moveX, -1), 2)
            moved.transform.y = min(max(item.transform.y + moveY, -1), 2)
            return .updateItem(videoID, moved)
        }
        let label = items.count == 1 ? "Move \(name(of: items[0]))" : "Move \(items.count) items"
        if agentOrigin != nil {
            perform(ops, label: label)
        } else {
            do { try editor.applyJoining(ops, label: label) } catch { lastError = "\(error)" }
        }
        return true
    }
}

/// Watches the keyboard for ← → ↑ ↓ in the editor window and nudges the selected picture,
/// unless you're typing (the transcript, a text field) or a sheet is open.
@MainActor
final class ArrowNudgeMonitor {
    private var monitor: Any?

    func start(_ session: EditorSession) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak session] event in
            guard let session, Self.handle(event, session: session) else { return event }
            return nil          // handled: nobody else gets it
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func handle(_ event: NSEvent, session: EditorSession) -> Bool {
        // ← 123, → 124, ↓ 125, ↑ 126; alone or with ⇧ (arrow keys also carry the
        // "function" and "numeric pad" flags).
        let move: (Int, Int)
        switch event.keyCode {
        case 123: move = (-1, 0)
        case 124: move = (1, 0)
        case 125: move = (0, 1)
        case 126: move = (0, -1)
        default: return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        guard flags.isSubset(of: [.shift]) else { return false }
        // Only in the editor window, with no sheet over it, and not while typing.
        guard let window = event.window, !(window is NSPanel), window.attachedSheet == nil,
              !(window.identifier?.rawValue.contains("Settings") ?? false),
              !(window.firstResponder is NSText) else { return false }
        return session.nudgeSelection(dx: move.0, dy: move.1, big: flags.contains(.shift))
    }
}

