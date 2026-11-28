import AppKit
import EditorCore

/// Right-click on a scene in the timeline (QUICK-006): Zoom straight from the menu, instead
/// of cut → select → zoom → type an amount.
extension TimelineView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard case .spine = hit(at: p),
              let placed = session.scenePiece(at: max(0, min(session.resolved.duration, time(for: p.x)))) else { return nil }
        let current = placed.segment.zoom
        let ease = current?.easeSeconds ?? EditorSession.defaultZoom.easeSeconds

        let menu = NSMenu()
        let header = NSMenuItem(title: "Zoom Scene", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        // The default first (Z does the same for the scene under the playhead), then the others.
        let defaultAmount = EditorSession.defaultZoom.amount
        var amounts = [defaultAmount] + Zoom.presets.filter { abs($0 - defaultAmount) > 0.001 }
        if let c = current?.amount, !amounts.contains(where: { abs($0 - c) < 0.001 }) { amounts.append(c) }
        for amount in amounts {
            let title = "Zoom \(Int((amount * 100).rounded()))%" + (amount == defaultAmount ? "  (default)" : "")
            let item = NSMenuItem(title: title, action: #selector(zoomFromMenu(_:)), keyEquivalent: "")
            item.representedObject = ZoomChoice(segment: placed.segment.id, zoom: Zoom(amount: amount, easeSeconds: ease))
            item.state = current.map { abs($0.amount - amount) < 0.001 } ?? false ? .on : .off
            menu.addItem(item)
        }
        let custom = NSMenuItem(title: "Custom…", action: #selector(customZoomFromMenu(_:)), keyEquivalent: "")
        custom.representedObject = ZoomChoice(segment: placed.segment.id, zoom: current ?? EditorSession.defaultZoom,
                                              time: placed.timeline.start)
        menu.addItem(custom)
        menu.addItem(.separator())
        // Instant punch-in vs eased: flips the scene's zoom (or the choice for a new one).
        let punch = NSMenuItem(title: "Punch In (No Ease)", action: #selector(zoomFromMenu(_:)), keyEquivalent: "")
        var flipped = current ?? EditorSession.defaultZoom
        flipped.easeSeconds = ease == 0 ? max(0.1, EditorSession.defaultZoom.easeSeconds) : 0
        punch.representedObject = ZoomChoice(segment: placed.segment.id, zoom: flipped)
        punch.state = ease == 0 ? .on : .off
        menu.addItem(punch)
        if current != nil {
            let remove = NSMenuItem(title: "Remove Zoom", action: #selector(zoomFromMenu(_:)), keyEquivalent: "")
            remove.representedObject = ZoomChoice(segment: placed.segment.id, zoom: nil)
            menu.addItem(remove)
        }
        for item in menu.items { item.target = self }
        return menu
    }

    @objc func zoomFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ZoomChoice else { return }
        session.setSceneZoom(choice.segment, choice.zoom)
    }

    /// Custom: zooms with the current (or default) amount and moves the playhead into the
    /// scene, so the scene inspector shows its Zoom slider to set any amount.
    @objc func customZoomFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ZoomChoice else { return }
        session.selection = .none
        if let t = choice.time, !(session.sceneAtPlayhead?.segment.id == choice.segment) { session.seek(to: t + 0.01) }
        session.setSceneZoom(choice.segment, choice.zoom)
    }
}

/// What a Zoom menu item does.
final class ZoomChoice: NSObject {
    let segment: SegmentID
    let zoom: Zoom?
    let time: Double?
    init(segment: SegmentID, zoom: Zoom?, time: Double? = nil) {
        self.segment = segment; self.zoom = zoom; self.time = time
    }
}
