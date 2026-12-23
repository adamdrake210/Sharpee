import AppKit
import EditorCore

/// Right-click on a scene in the timeline (QUICK-006): Zoom straight from the menu, instead
/// of cut → select → zoom → type an amount. (On a layer item: Copy, Paste… in `itemMenu`;
/// on a layer's name: Delete Layer and New Layer in `layerMenu`.)
extension TimelineView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if case .header = hit(at: p), p.y >= metrics.rulerHeight { return layerMenu(at: p) }
        if case .clip(let id) = hit(at: p) { return itemMenu(for: id, at: max(0, min(session.resolved.duration, time(for: p.x)))) }
        guard case .spine = hit(at: p),
              let placed = session.scenePiece(at: max(0, min(session.resolved.duration, time(for: p.x)))) else { return nil }
        let current = placed.segment.zoom
        let ease = current?.easeSeconds ?? EditorSession.defaultZoom.easeSeconds

        let menu = NSMenu()
        // On (or right next to) an orange cut marker: put the removed words back, as the
        // transcript's hover popover does. 6 pt either side, so the 2 pt line is easy to hit.
        if let cut = TimelineData.cutMarker(near: time(for: p.x), tolerance: Double(6 / pixelsPerSecond),
                                            resolved: session.resolved, tokens: session.scriptTokens) {
            let words = cut.removedText.count > 40 ? String(cut.removedText.prefix(40)) + "…" : cut.removedText
            let restore = NSMenuItem(title: "Restore \u{201C}\(words)\u{201D} (\(String(format: "%.1f", cut.duration)) s)",
                                     action: #selector(restoreCutFromMenu(_:)), keyEquivalent: "")
            restore.representedObject = cut
            menu.addItem(restore)
            menu.addItem(.separator())
        }
        // Image search for this spot (OVL-007).
        let image = NSMenuItem(title: "Insert Image…", action: #selector(insertImageFromMenu(_:)), keyEquivalent: "")
        image.representedObject = time(for: p.x)
        menu.addItem(image)
        let broll = NSMenuItem(title: "Insert B-roll…", action: #selector(insertBrollFromMenu(_:)), keyEquivalent: "")
        broll.representedObject = time(for: p.x)
        menu.addItem(broll)
        for (title, kind) in [("Insert Music…", AudioSearch.Kind.music), ("Insert Sound Effect…", .soundEffect)] {
            let item = NSMenuItem(title: title, action: #selector(insertAudioFromMenu(_:)), keyEquivalent: "")
            item.representedObject = [time(for: p.x), kind.rawValue] as [Any]
            menu.addItem(item)
        }
        menu.addItem(.separator())
        // Right-clicking inside a dragged-out stretch: its sound level first (AUD-001).
        if case .range(let r) = session.selection, r.contains(time(for: p.x)) {
            addVolumeItems(to: menu, target: self, action: #selector(volumeFromMenu(_:)))
            addSpeedItems(to: menu, target: self, action: #selector(speedFromMenu(_:)))
            menu.addItem(.separator())
        }
        addFreezeItems(to: menu, at: time(for: p.x), target: self, action: #selector(freezeFromMenu(_:)))
        let delete = NSMenuItem(title: "Delete Scene", action: #selector(deleteSceneFromMenu(_:)), keyEquivalent: "")
        delete.representedObject = time(for: p.x)
        menu.addItem(delete)
        // Join: the ⇧-clicked scenes become one; otherwise this scene joins the one before it.
        if !session.selectedSceneJoins.isEmpty {
            menu.addItem(NSMenuItem(title: "Join Scenes", action: #selector(joinSelectedScenesFromMenu(_:)), keyEquivalent: ""))
        } else if let id = session.previousSceneJoin(at: time(for: p.x)) {
            let join = NSMenuItem(title: "Join with Previous Scene", action: #selector(joinPreviousSceneFromMenu(_:)), keyEquivalent: "")
            join.representedObject = id
            menu.addItem(join)
        }
        // LIB-004: the dragged-out stretch under the click, or else the scene, into the library.
        if let stretch = session.libraryStretch(at: time(for: p.x)) {
            let save = NSMenuItem(title: stretch.isSelection ? "Save Selection to Library…" : "Save Scene to Library…",
                                  action: #selector(saveToLibraryFromMenu(_:)), keyEquivalent: "")
            save.representedObject = [stretch.range.start, stretch.range.end]
            menu.addItem(save)
        }
        menu.addItem(.separator())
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

    /// Right-click in the layer names column: delete the layer under the pointer (not the
    /// scene row), or add a new empty layer of any kind.
    private func layerMenu(at p: NSPoint) -> NSMenu {
        let menu = NSMenu()
        if let i = rowRects().firstIndex(where: { $0.minY <= p.y && p.y < $0.maxY }),
           let id = data.rows[i].layerID, let layer = session.video.layer(id) {
            let rename = NSMenuItem(title: "Rename Layer…", action: #selector(renameLayerFromMenu(_:)), keyEquivalent: "")
            rename.representedObject = id
            rename.target = self
            menu.addItem(rename)
            if !layer.kind.isAudio {
                menu.addItem(.separator())
                addStackItems(for: id, to: menu)
                menu.addItem(.separator())
            }
            let count = layer.items.count
            let title = count == 0 ? "Delete Layer \"\(layer.name)\""
                : "Delete Layer \"\(layer.name)\" and Its \(count) Item\(count == 1 ? "" : "s")"
            let delete = NSMenuItem(title: title, action: #selector(deleteLayerFromMenu(_:)), keyEquivalent: "")
            delete.representedObject = id
            delete.target = self
            menu.addItem(delete)
            menu.addItem(.separator())
        }
        let sub = NSMenu()
        for (kind, name) in EditorSession.addableLayers {
            let item = NSMenuItem(title: name, action: #selector(addLayerFromMenu(_:)), keyEquivalent: "")
            item.representedObject = kind.rawValue
            item.target = self
            sub.addItem(item)
        }
        let add = NSMenuItem(title: "New Layer", action: nil, keyEquivalent: "")
        add.submenu = sub
        menu.addItem(add)
        return menu
    }

    /// Move Forward / Move Back / Bring to Front / Send to Back for a layer, each greyed out
    /// when the layer can't go that way. The shortcuts are shown as a reminder (⌘] / ⌘[).
    func addStackItems(for id: LayerID, to menu: NSMenu) {
        let moves: [(String, EditOperation.StackMove, String, NSEvent.ModifierFlags)] = [
            ("Move Forward", .forward, "]", .command), ("Move Back", .backward, "[", .command),
            ("Bring to Front", .toFront, "]", [.command, .shift]), ("Send to Back", .toBack, "[", [.command, .shift]),
        ]
        for (title, move, key, modifiers) in moves {
            let item = NSMenuItem(title: title, action: #selector(moveLayerFromMenu(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.representedObject = (id, move)
            item.target = self
            menu.addItem(item)       // greyed out by validateMenuItem when it can't go that way
        }
    }

    @objc func moveLayerFromMenu(_ sender: NSMenuItem) {
        guard let (id, move) = sender.representedObject as? (LayerID, EditOperation.StackMove) else { return }
        session.moveLayer(id, move)
    }

    @objc func deleteLayerFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? LayerID else { return }
        session.deleteLayer(id)
    }

    /// Asks for the new name in a small sheet on the window, with the current name selected.
    @objc func renameLayerFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? LayerID, let layer = session.video.layer(id),
              let window else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Layer"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: layer.name)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 22)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [session] response in
            if response == .alertFirstButtonReturn { session.renameLayer(id, to: field.stringValue) }
        }
    }

    @objc func addLayerFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = LayerKind(rawValue: raw) else { return }
        session.addLayer(kind)
    }

    @objc func insertImageFromMenu(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? Double else { return }
        session.openImageSearch(at: t)
    }

    @objc func insertBrollFromMenu(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? Double else { return }
        session.openBrollSearch(at: t)
    }

    @objc func insertAudioFromMenu(_ sender: NSMenuItem) {
        guard let parts = sender.representedObject as? [Any], let t = parts.first as? Double,
              let raw = parts.last as? String, let kind = AudioSearch.Kind(rawValue: raw) else { return }
        session.openAudioSearch(kind, at: t)
    }

    @objc func restoreCutFromMenu(_ sender: NSMenuItem) {
        guard let cut = sender.representedObject as? CutMarker else { return }
        session.restore(cut)
    }

    @objc func joinSelectedScenesFromMenu(_ sender: NSMenuItem) { session.joinSelectedScenes() }
    @objc func joinPreviousSceneFromMenu(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? SegmentID { session.joinScenes(id) }
    }

    @objc func deleteSceneFromMenu(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? Double else { return }
        session.deleteScene(at: t)
    }

    @objc func volumeFromMenu(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        session.setSelectionVolume(v)
    }
    @objc func speedFromMenu(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { session.setSpeed(v) }
    }
    @objc func freezeFromMenu(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [Double], v.count == 2 else { return }
        session.seek(to: v[0])
        session.insertFreeze(seconds: v[1])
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

/// "Mute Selection" and a Volume submenu, shared by the timeline and transcript menus.
@MainActor func addVolumeItems(to menu: NSMenu, target: AnyObject, action: Selector) {
    let mute = NSMenuItem(title: "Mute Selection", action: action, keyEquivalent: "")
    mute.representedObject = 0.0
    mute.target = target
    menu.addItem(mute)
    let sub = NSMenu()
    for v in EditorSession.volumeChoices where v > 0 {
        let item = NSMenuItem(title: EditorSession.volumeTitle(v), action: action, keyEquivalent: "")
        item.representedObject = v
        item.target = target
        sub.addItem(item)
    }
    let volume = NSMenuItem(title: "Selection Volume", action: nil, keyEquivalent: "")
    volume.submenu = sub
    menu.addItem(volume)
}

/// "Selection Speed ▸ 0.5×… 4×, Normal Speed" (speed changes): each item's
/// representedObject is the speed (1 = normal).
@MainActor func addSpeedItems(to menu: NSMenu, target: AnyObject, action: Selector) {
    let sub = NSMenu()
    for choice in EditorSession.speedChoices {
        let item = NSMenuItem(title: choice.name, action: action, keyEquivalent: "")
        item.representedObject = choice.speed
        item.target = target
        sub.addItem(item)
    }
    sub.addItem(.separator())
    let normal = NSMenuItem(title: "Normal Speed", action: action, keyEquivalent: "")
    normal.representedObject = 1.0
    normal.target = target
    sub.addItem(normal)
    let speed = NSMenuItem(title: "Selection Speed", action: nil, keyEquivalent: "")
    speed.submenu = sub
    menu.addItem(speed)
}

/// "Freeze Frame Here ▸ 1 s… 5 s": each item's representedObject is [time, seconds].
@MainActor func addFreezeItems(to menu: NSMenu, at time: Double, target: AnyObject, action: Selector) {
    let sub = NSMenu()
    for seconds in EditorSession.freezeChoices {
        let item = NSMenuItem(title: "\(Int(seconds)) s", action: action, keyEquivalent: "")
        item.representedObject = [time, seconds]
        item.target = target
        sub.addItem(item)
    }
    let freeze = NSMenuItem(title: "Freeze Frame Here", action: nil, keyEquivalent: "")
    freeze.submenu = sub
    menu.addItem(freeze)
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

extension TimelineView {
    @objc func saveToLibraryFromMenu(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? [Double], t.count == 2 else { return }
        session.askToSaveToLibrary(TimeRange(t[0], t[1]))
    }
}
