import AppKit
import EditorCore

/// Arrow keys move the selected picture (a screen recording, camera bubble, image, title or
/// captions) a little at a time on the video, for exact placing; in a Short, ← → on a selected
/// scene slide its recording across the frame.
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
        // No picture on a layer selected: a selected scene (take) in a Short moves its crop.
        guard !items.isEmpty else { return nudgeSceneCrop(dx: dx, big: big) }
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

// MARK: A Short's scenes

extension EditorSession {
    /// The selected scenes (takes) whose framing can move: in a vertical Short, recordings
    /// wider than the frame, so only part of the picture shows (SHORT-004).
    var croppableScenes: [Segment] {
        guard video.canvas.isVertical, case .items(let ids, let scenes) = selection,
              !scenes.isEmpty, ids.allSatisfy({ video.item($0)?.layer.kind.isAudio ?? true }) else { return [] }
        return video.spine.filter { segment in
            guard scenes.contains(segment.id), let source = project.source(segment.source) else { return false }
            return source.kind != .audio && hasRoomToCrop(source)
        }
    }

    /// Where a scene's crop is now (0…1 across the recording): set by hand, or where the
    /// face is (at the playhead if it's in that scene, else at the scene's start), or the middle.
    func currentCropX(of segment: Segment) -> Double {
        if let x = segment.cropX { return x }
        guard video.followsFace, let track = faceTracks[segment.source] else { return 0.5 }
        if let placed = scenePiece(at: playhead), sceneStart(of: placed.segment.id) == segment.id {
            return track.x(at: placed.segment.range.start + (playhead - placed.timeline.start))
        }
        return track.x(at: segment.range.start)
    }

    /// ← → on a selected scene in a Short: slides the recording across the frame by
    /// `dx` presses, the same 4 output pixels a press (40 with ⇧) as a picture on a layer.
    /// → moves the picture right (showing more of its left side), like dragging it.
    /// Up and down do nothing here: the picture is exactly as tall as the frame.
    func nudgeSceneCrop(dx: Int, big: Bool) -> Bool {
        let scenes = croppableScenes
        guard !scenes.isEmpty, dx != 0 else { return false }
        let step = Self.nudgePixels * (big ? 10 : 1) * Double(dx)
        let ops = scenes.compactMap { segment -> EditOperation? in
            guard let source = project.source(segment.source), source.pixelHeight > 0 else { return nil }
            // The recording is scaled to the frame's height, so it's this many output pixels wide.
            let pictureWidth = Double(video.canvas.height) * Double(source.pixelWidth) / Double(source.pixelHeight)
            let x = min(1, max(0, currentCropX(of: segment) - step / pictureWidth))
            return .setSceneCrop(videoID, segment.id, x)
        }
        guard !ops.isEmpty else { return false }
        let label = ops.count == 1 ? "Move crop" : "Move \(ops.count) crops"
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

