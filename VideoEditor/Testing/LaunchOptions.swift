import SwiftUI
import CoreText
import AppKit
import EditorCore

#if DEBUG     // Test switches only: left out of Release builds.

/// Launch options for testing and screenshots, e.g.
/// `VideoEditor -windowSize 1512x982 -appearance light`.
/// (A tiling window manager such as Amethyst will override the window size.)
/// Media testing: `-projectsFolder ~/tmp/projects -newProjectFrom movie.mov -seekTo 12.5 -autoplay YES`.
enum LaunchOptions {
    /// The window content is rebuilt when another project opens; only act on the first launch.
    private static var mediaApplied = false

    static func applyMedia(_ app: AppState) {
        // -testFontFile font.ttf: makes that font usable by this run of the app only (nothing is
        // installed), e.g. to test the end card in Manrope.
        if let path = UserDefaults.app.string(forKey: "testFontFile") {
            CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: (path as NSString).expandingTildeInPath) as CFURL, .process, nil)
        }
        guard !mediaApplied else { return }
        mediaApplied = true
        let defaults = UserDefaults.app
        Task {
            await openOrCreate(app, defaults)
            await applyEdits(app, defaults)
            await applySceneAndSoundChanges(app, defaults)
            await applyTextAndTitles(app, defaults)
            await applyClipboardAndCombos(app, defaults)
            await applyProjectAndShorts(app, defaults)
            await applyRecording(app, defaults)
            await applyVoiceover(app, defaults)
            await applyMarkersAndAgents(app, defaults)
            await applyCaptions(app, defaults)
            await applyLookAndSound(app, defaults)
            await applyExport(app, defaults)
        }
    }

    /// Opens or makes the project, then moves the playhead and plays.
    private static func openOrCreate(_ app: AppState, _ defaults: UserDefaults) async {
        // -testVocabulary "Kipsta;Česko=Čechách": the vocabulary to use (term=misheard,…).
        if let spec = defaults.string(forKey: "testVocabulary") {
            var v = Vocabulary()
            for entry in spec.split(separator: ";") {
                let parts = entry.split(separator: "=").map(String.init)
                v.add(parts[0], misheardAs: parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : [])
            }
            VocabularyStore.vocabulary = v
        }
        // -openProject <package>: opens an existing project (e.g. one a test made earlier).
        if let path = defaults.string(forKey: "openProject") {
            app.open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        if let path = defaults.string(forKey: "newProjectFrom") {
            await app.createProject(from: [URL(fileURLWithPath: (path as NSString).expandingTildeInPath)])
        }
        try? await Task.sleep(for: .seconds(1))
        if defaults.object(forKey: "seekTo") != nil { app.session.seek(to: defaults.double(forKey: "seekTo")) }
        if defaults.bool(forKey: "autoplay") { app.session.togglePlay() }
    }

    /// Cuts, scene boundaries and transitions, inserted and deleted scenes, dropped files.
    private static func applyEdits(_ app: AppState, _ defaults: UserDefaults) async {
        // Testing: -testCut 60,62 cuts that stretch; -exportTo file.mp4 [-exportCodec hevc]
        // exports (with subtitles) once the recordings are open.
        if let cut = defaults.string(forKey: "testCut")?.split(separator: ",").compactMap({ Double($0) }), cut.count == 2 {
            app.session.selection = .range(TimeRange(cut[0], cut[1]))
            app.session.deleteSelection()
        }
        // -testTransition 10,0.8;20,0;25,1,zoom: scene boundaries at 10 s (0.8 s crossfade),
        // 20 s (no transition) and 25 s (1 s cross zoom).
        for spec in (defaults.string(forKey: "testTransition") ?? "").split(separator: ";") {
            let parts = spec.split(separator: ",")
            let v = parts.prefix(2).compactMap { Double($0) }
            guard v.count == 2 else { continue }
            app.session.seek(to: v[0])
            app.session.splitAtPlayhead()
            let kind: EditorCore.Transition.Kind = parts.count > 2 && parts[2] == "zoom" ? .crossZoom : .crossfade
            if v[1] > 0, let placed = app.session.resolved.segments.first(where: { abs($0.timeline.start - v[0]) < 0.05 }) {
                app.session.setTransition(placed.segment.id, EditorCore.Transition(kind: kind, duration: v[1]))
            }
        }
        // -testInsertScene 20: a blank scene inserted at 20 s.
        if defaults.object(forKey: "testInsertScene") != nil {
            app.session.insertBlankScene(at: defaults.double(forKey: "testInsertScene"))
        }
        // -testDeleteSceneAt 21: right-click ▸ Delete Scene at 21 s (as a click on the scene, then Delete).
        if defaults.object(forKey: "testDeleteSceneAt") != nil {
            app.session.deleteScene(at: defaults.double(forKey: "testDeleteSceneAt"))
        }
        // -testDrop "a.mp4@replace;b.mp4@layer,3;c.jpg@scene,0": drop files as if dragged
        // from the library (onto the first blank scene, a layer at 3 s, a new scene at 0 s).
        for spec in (defaults.string(forKey: "testDrop") ?? "").split(separator: ";") {
            let parts = spec.split(separator: "@")
            guard parts.count == 2 else { continue }
            let url = URL(fileURLWithPath: (String(parts[0]) as NSString).expandingTildeInPath)
            let target = parts[1].split(separator: ",")
            let t = target.count > 1 ? Double(target[1]) ?? 0 : 0
            // Wait for the previous drop to land (it reads the file first).
            try? await Task.sleep(for: .seconds(2))
            switch target[0] {
            case "replace":
                if let blank = app.session.resolved.segments.first(where: {
                    app.session.project.source($0.segment.source)?.isBlank == true }) {
                    app.session.dropMedia([url], .replaceScene(blank.segment.id))
                }
            case "scene": app.session.dropMedia([url], .insertScene(at: t))
            default: app.session.dropMedia([url], .layer(nil, at: t))
            }
        }
        try? await Task.sleep(for: .seconds(2))
    }

    /// Scene settings, volume of stretches, and trims, moves, fades and levels of sound items.
    private static func applySceneAndSoundChanges(_ app: AppState, _ defaults: UserDefaults) async {
        // -testScene "30,vol,0.3;10,zoomIn,1.4;20,zoom,1.2,0" (zoom: amount, ease seconds): the scene at 30 s at 30% volume, the one at
        // 10 s with a Ken Burns zoom in to 140% (any KenBurns.Kind name).
        for spec in (defaults.string(forKey: "testScene") ?? "").split(separator: ";") {
            let parts = spec.split(separator: ",").map(String.init)
            guard parts.count >= 2, let t = Double(parts[0]),
                  let placed = app.session.resolved.segment(at: t) else { continue }
            let value = parts.count > 2 ? Double(parts[2]) : nil
            if parts[1] == "zoom" {             // 20,zoom,1.2[,0 = punch-in]
                var z = EditorSession.defaultZoom
                if let value { z.amount = value }
                if parts.count > 3, let e = Double(parts[3]) { z.easeSeconds = e }
                app.session.setSceneZoom(placed.segment.id, z)
            } else if parts[1] == "vol" {
                app.session.setSceneVolume(placed.segment.id, value ?? 1)
            } else if let kind = KenBurns.Kind(rawValue: parts[1]) {
                app.session.setKenBurns(placed.segment.id, KenBurns(kind: kind, amount: value ?? 1.2))
            }
        }
        // -testRangeVolume "5,8,0;10,12,0.5": the stretch 5–8 s muted, 10–12 s at 50%.
        for spec in (defaults.string(forKey: "testRangeVolume") ?? "").split(separator: ";") {
            let v = spec.split(separator: ",").compactMap { Double($0) }
            guard v.count == 3 else { continue }
            app.session.selection = .range(TimeRange(v[0], v[1]))
            app.session.setSelectionVolume(v[2])
        }
        // -testTrimStart 4: drags the start of the first item on a sound or music layer 4 s
        // later, as the timeline does.
        if defaults.object(forKey: "testTrimStart") != nil,
           let item = app.session.video.layers.first(where: { $0.kind.isAudio })?.items.first,
           let original = app.session.resolved.itemTimes[item.id] {
            let start = original.start + defaults.double(forKey: "testTrimStart")
            app.session.moveItemEdge(item, atStart: true, to: app.session.resolved.anchor(at: start), from: original,
                                     newTime: TimeRange(start, original.end))
        }
        // -testMoveItem 5: drags the first item on a sound or music layer 5 s later (negative:
        // earlier), as the timeline does.
        if defaults.object(forKey: "testMoveItem") != nil,
           let item = app.session.video.layers.first(where: { $0.kind.isAudio })?.items.first,
           let original = app.session.resolved.itemTimes[item.id] {
            app.session.moveItem(item, from: original, toStart: original.start + defaults.double(forKey: "testMoveItem"))
        }
        // -testFade "2,3": fade in 2 s and out 3 s on every item on a sound or music layer.
        // -testDuck 0.3: those items turn down to 30% under speech (0 = off).
        // (Only with one of those switches: otherwise every project opened in a Debug build got
        // an empty "Test" step in its history.)
        let fadeOrDuck = defaults.object(forKey: "testFade") != nil || defaults.object(forKey: "testDuck") != nil
        for layer in app.session.video.layers where layer.kind.isAudio && fadeOrDuck {
            for var item in layer.items {
                if let f = defaults.string(forKey: "testFade")?.split(separator: ",").compactMap({ Double($0) }), f.count == 2 {
                    item.fadeIn = f[0]; item.fadeOut = f[1]
                }
                if defaults.object(forKey: "testDuck") != nil {
                    let d = defaults.double(forKey: "testDuck")
                    item.duck = d > 0 ? d : nil
                }
                app.session.updateItem(item, label: "Test")
            }
        }
        // -testItemVolume 0.25: that level on every item on a sound or music layer.
        if defaults.object(forKey: "testItemVolume") != nil {
            for layer in app.session.video.layers where layer.kind.isAudio {
                for item in layer.items { app.session.setItemVolume(item.id, defaults.double(forKey: "testItemVolume")) }
            }
        }
    }

    /// Find & replace, title styles and animation, titles.
    private static func applyTextAndTitles(_ app: AppState, _ defaults: UserDefaults) async {
        // -testFind "nechápu|NECHÁPU[|replace]": opens Find with that search (and replaces all).
        if let spec = defaults.string(forKey: "testFind")?.split(separator: "|").map(String.init), !spec.isEmpty {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.findQuery = spec[0]
            app.session.findReplacement = spec.count > 1 ? spec[1] : ""
            app.session.findBarShown = true
            if spec.count > 2 {
                let ops = FindReplace(query: spec[0]).corrections(in: app.session.project, replacement: spec[1])
                app.session.perform(ops, label: "Replace")
            }
        }
        // -testTitleStyle "name=Title style 1;font=Avenir Next;size=72": saves that title style
        // and makes it the default (as Save Style… and Make Default would). (Not JSON: macOS
        // reads an argument starting with "{" as a dictionary.) -testTitleAnimation "typewriter,fade".
        if let spec = defaults.string(forKey: "testTitleStyle") {
            var fields: [String: Any] = [:]
            for pair in spec.split(separator: ";") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                fields[kv[0]] = Double(kv[1]) ?? (kv[1] == "true" ? true : kv[1] == "false" ? false : kv[1] as Any)
            }
            if let data = try? JSONSerialization.data(withJSONObject: fields),
               let style = try? JSONDecoder().decode(TitleStyle.self, from: data) {
                TitleLibrary.save(style)
                TitleLibrary.setDefault(style.name)
            }
        }
        if let spec = defaults.string(forKey: "testTitleAnimation") {
            let parts = spec.split(separator: ",").map { TextAnimation(rawValue: String($0)) }
            EditorSession.lastTitleAnimation = (parts.first ?? nil, parts.count > 1 ? parts[1] : nil)
        }
        // -testTitles "5|Ř — hard sounds;12|Clean one|Clean lower · white": titles at 5 s and
        // 12 s (text, optional style), as if added with T at the playhead.
        for spec in (defaults.string(forKey: "testTitles") ?? "").split(separator: ";") {
            let parts = spec.split(separator: "|").map(String.init)
            guard parts.count >= 2, let t = Double(parts[0]) else { continue }
            app.session.selection = .none
            app.session.seek(to: t)
            app.session.addTitle(text: parts[1], style: parts.count > 2 ? TitleLibrary.style(named: parts[2]) : nil)
        }
    }

    /// Copy and paste (items, scenes, images), moving items, combos.
    private static func applyClipboardAndCombos(_ app: AppState, _ defaults: UserDefaults) async {
        // -testCopyPaste "20;30": selects every item on a layer (captions aren't copied),
        // copies them with ⌘C and pastes them at 20 s and at 30 s (⌘V); the last paste stays
        // selected. -testMoveSelected 1.5 then drags the selected items 1.5 s later together.
        if let times = defaults.string(forKey: "testCopyPaste")?.split(separator: ";").compactMap({ Double($0) }) {
            // Pasted items attach to the words spoken there: wait for the transcript.
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.select(items: Set(app.session.video.layers.flatMap(\.items).map(\.id)))
            app.session.copyItems()
            for t in times { app.session.seek(to: t); app.session.pasteItems() }
        }
        // -testCopyScene 110: selects the scene piece at 110 s, copies it (⌘C) and pastes it
        // at the very start (⌘V), with whatever is locked to it.
        if defaults.object(forKey: "testCopyScene") != nil,
           let placed = app.session.resolved.segment(at: defaults.double(forKey: "testCopyScene")) {
            app.session.select(items: [], scenes: [placed.segment.id])
            _ = app.session.copyItems()
            app.session.seek(to: 0)
            app.session.pasteItems()
        }
        // -testPasteImage "12|/path/a.png;20|/path/b.jpg": puts each file's image (as TIFF,
        // like Preview does) on a private test pasteboard and pastes it at that time, as ⌘V
        // with an image copied. (Never the real clipboard: that's the user's.)
        for spec in (defaults.string(forKey: "testPasteImage") ?? "").split(separator: ";") {
            let parts = spec.split(separator: "|").map(String.init)
            guard parts.count == 2, let t = Double(parts[0]), let image = NSImage(contentsOfFile: parts[1]),
                  let tiff = image.tiffRepresentation else { continue }
            let pb = NSPasteboard(name: NSPasteboard.Name("VideoEditorTestPaste"))
            pb.clearContents()
            pb.setData(tiff, forType: .tiff)
            app.session.seek(to: t)
            app.session.pasteFromSystemClipboard(pb)
            try? await Task.sleep(for: .seconds(1))            // the paste saves the file first
            pb.releaseGlobally()
        }
        // -testFullScreen YES: makes the selected image or video fill the frame (inspector ▸
        // Full screen), e.g. to see it cover a title or captions.
        if defaults.bool(forKey: "testFullScreen"), case .item(let id) = app.session.selection,
           var item = app.session.video.item(id)?.item {
            item.transform = Transform(x: 0, y: 0, scale: 1)
            app.session.updateItem(item, label: "Full screen")
        }
        // -testStack back (or forward, front, toBack): moves the selected item's layer, as
        // ⌘[ / ⌘] / ⇧⌘] / ⇧⌘[ do, e.g. a pasted image behind the titles (QUICK-010).
        if let raw = defaults.string(forKey: "testStack") {
            let move: EditOperation.StackMove? = switch raw {
            case "forward": .forward
            case "back": .backward
            case "front": .toFront
            case "toBack": .toBack
            default: nil
            }
            if let move { app.session.moveSelectedLayer(move) }
        }
        // -testSaveToLibrary "12,18,Name": saves that stretch (seconds) into the library (LIB-004),
        // as Save to Library… does, without asking for the name.
        if let parts = defaults.string(forKey: "testSaveToLibrary")?.split(separator: ",", maxSplits: 2).map(String.init),
           parts.count >= 2, let a = Double(parts[0]), let b = Double(parts[1]) {
            let range = TimeRange(a, b)
            app.session.saveToLibrary(range, name: parts.count > 2 ? parts[2] : app.session.suggestedClipName(for: range))
        }
        // -testColour neutralise: Neutralise on the scene at the playhead (FX-002); or
        // -testColour "0.5,0,0.3,0.2,-1" (temperature, tint, exposure, contrast, saturation).
        if let spec = defaults.string(forKey: "testColour"), let scene = app.session.sceneAtPlayhead {
            if spec == "neutralise" {
                await app.session.neutralise(scene.segment.id)
            } else {
                let v = spec.split(separator: ",").compactMap { Double($0) }
                if v.count == 5 {
                    app.session.setSceneColor(scene.segment.id, ColorAdjust(temperature: v[0], tint: v[1], exposure: v[2],
                                                                            contrast: v[3], saturation: v[4]))
                }
            }
        }
        if defaults.object(forKey: "testMoveSelected") != nil {
            let moves = app.session.selectedItemIDs.compactMap { id in
                app.session.video.item(id).flatMap { found in app.session.resolved.itemTimes[id].map { (found.item, $0) } }
            }
            app.session.moveItems(moves, by: defaults.double(forKey: "testMoveSelected"))
        }
        // -testCombo "Title + boom|20;30-36": saves every item on a layer as a combo, then
        // inserts it at 20 s (playhead) and fitted to the stretch 30–36 s (as if selected).
        // -testComboPalette YES then opens the palette (;).
        if let spec = defaults.string(forKey: "testCombo")?.split(separator: "|").map(String.init), spec.count == 2 {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.select(items: Set(app.session.video.layers.flatMap(\.items).map(\.id)))
            app.session.saveSelectionAsCombo(named: spec[0])
            if let combo = ComboStore.shared.combos.last {
                for place in spec[1].split(separator: ";") {
                    let t = place.split(separator: "-").compactMap { Double($0) }
                    if t.count == 2 {
                        app.session.selection = .range(TimeRange(t[0], t[1]))
                    } else if let at = t.first {
                        app.session.selection = .none
                        app.session.seek(to: at)
                    }
                    app.session.insertCombo(combo.id)
                }
            }
        }
        if defaults.bool(forKey: "testComboPalette") { app.session.comboPaletteShown = true }
    }

    /// Renaming the project, making a Short, the home screen.
    private static func applyProjectAndShorts(_ app: AppState, _ defaults: UserDefaults) async {
        // -testRename "Why I live in Czechia": renames the open project (once nothing is
        // writing into it), then adds a title, which must be saved in the renamed folder.
        if let name = defaults.string(forKey: "testRename"), let url = app.session.packageURL {
            for _ in 0..<120 where app.session.busyWithFiles != nil { try? await Task.sleep(for: .seconds(1)) }
            do { try app.renameProject(at: url, to: name) } catch { app.session.lastError = error.localizedDescription }
            app.session.seek(to: 5)
            app.session.addTitle(text: "After rename")
        }
        // -testShort "5,20;30,35": a Short from those stretches (seconds) of the long-form, opened.
        if let spec = defaults.string(forKey: "testShort") {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            let ranges = spec.split(separator: ";").compactMap { part -> TimeRange? in
                let v = part.split(separator: ",").compactMap { Double($0) }
                return v.count == 2 ? TimeRange(v[0], v[1]) : nil
            }
            app.session.newShort(ranges: ranges)
            app.session.seek(to: 2)
        }
        // -testHome grid|list: two copies of the project ("Another talk", "Shorts ideas"), a
        // project on a drive that isn't there (offline), then the home screen in that view.
        if let mode = defaults.string(forKey: "testHome"), let package = app.session.packageURL {
            for name in ["Another talk", "Shorts ideas"] {
                let copy = package.deletingLastPathComponent().appending(path: name + ".vedproj")
                try? FileManager.default.copyItem(at: package, to: copy)
            }
            ProjectIndex.noteOpened(URL(fileURLWithPath: "/Volumes/Old Drive/Prague walk.vedproj"))
            UserDefaults.app.set(mode, forKey: "HomeViewMode")
            app.goHome()
        }
        // -testMoveProject drive|computer [-driveProjectsFolder path]: moves the open project
        // there (the progress sheet shows), then it opens again from its new place.
        if let place = defaults.string(forKey: "testMoveProject").flatMap(ProjectPlace.init(rawValue:)) {
            try? await Task.sleep(for: .seconds(2))
            app.moveOpenProject(to: place)
        }
    }

    /// Devices, recording (test pattern, no camera or microphone) and the sync check.
    private static func applyRecording(_ app: AppState, _ defaults: UserDefaults) async {
        // -testListDevices file.txt: writes the cameras and microphones the recorder offers
        // (listing doesn't open them, so no permission is needed).
        if let path = defaults.string(forKey: "testListDevices") {
            let d = CaptureDevices()
            let text = "cameras:\n" + d.cameras.map { "  " + $0.name }.joined(separator: "\n")
                + "\nmicrophones:\n" + d.microphones.map { "  " + $0.name }.joined(separator: "\n")
                + "\nphones:\n" + d.phones.map { "  " + $0.name }.joined(separator: "\n")
            try? text.write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
        }
        // -testOpenRecorder camera: opens the recorder in that mode (as Record ▸ Camera… does), and
        // keeps it open, to see what the real camera does when the recorder opens.
        if let name = defaults.string(forKey: "testOpenRecorder"), let mode = Recorder.Mode(rawValue: name) {
            app.session.recorder.overPlayback = nil
            app.session.recorder.mode = mode
            app.session.recorderShown = true
        }
        // -testRecordOver "3,9" -testSyncLog file: records a test pattern as the screen while the
        // video plays from 3 s to 9 s (muted), stops by itself, places it locked to speech,
        // and writes how far playback was from the recording clock while recording.
        if let spec = defaults.string(forKey: "testRecordOver")?.split(separator: ",").compactMap({ Double($0) }), let start = spec.first {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.playback?.player.isMuted = true
            let recorder = app.session.recorder
            recorder.mode = .screenOnly
            recorder.overPlayback = Recorder.OverPlayback(start: start, end: spec.count > 1 ? spec[1] : nil)
            await recorder.testRecord([60], session: app.session)
            if let path = defaults.string(forKey: "testSyncLog") {
                let lines = [String(format: "start %.4f %.4f", start, recorder.playbackHostStart)]
                    + recorder.syncLog.map { String(format: "%.4f %.4f", $0.player, $0.host) }
                try? lines.joined(separator: "\n").write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
            }
        }
        // -testRecordFake "3,2,3": records a test pattern and tone (no camera or microphone):
        // 3 s, pause 2 s, 3 s more, then stops and places it (-RecorderPlacement scene|layer).
        // -testSyncCheck <movie>: measures the picture delay of a clap movie, printed to ~/tmp/synccheck.txt.
        if let path = defaults.string(forKey: "testSyncCheck") {
            let text: String
            do { text = String(format: "%.3f", try await CameraCapture().testSyncCheck(URL(fileURLWithPath: path))) }
            catch { text = "error \(error)" }
            try? text.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/tmp/synccheck.txt"), atomically: true, encoding: .utf8)
        }
        // -testRecordLive 60: records that many seconds with the real camera and microphone chosen
        // in the recorder (3-2-1 and all), then stops and places the take. For checking a real
        // camera's pictures end to end (e.g. frozen moments, 2026-12-18).
        if let seconds = defaults.object(forKey: "testRecordLive").flatMap({ Double("\($0)") }) {
            for _ in 0..<120 where app.session.packageURL == nil { try? await Task.sleep(for: .seconds(0.5)) }
            let recorder = app.session.recorder
            app.session.recorderShown = true
            for _ in 0..<60 where !recorder.canRecord { try? await Task.sleep(for: .seconds(0.5)) }
            recorder.record()
            try? await Task.sleep(for: .seconds(seconds + 3.2))      // the countdown, then the take
            await recorder.stop()
        }
        if let spec = defaults.string(forKey: "testRecordFake") {
            let steps = spec.split(separator: ",").compactMap { Double($0) }
            await app.session.recorder.testRecord(steps, session: app.session)
            // -testSyncLog file: (with -RecorderPlacement layer) where the video playing along was
            // against the recording clock, as with -testRecordOver.
            if let path = defaults.string(forKey: "testSyncLog") {
                let recorder = app.session.recorder
                let lines = ["problem \(recorder.problem ?? "-") error \(app.session.lastError ?? "-")", String(format: "start %.4f %.4f", app.session.playhead, recorder.playbackHostStart)]
                    + recorder.syncLog.map { String(format: "%.4f %.4f", $0.player, $0.host) }
                try? lines.joined(separator: "\n").write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
            }
            // -testUndoAfterRecord YES: then undoes it, leaving an unused take (the Takes list).
            if defaults.bool(forKey: "testUndoAfterRecord") {
                try? await Task.sleep(for: .seconds(1))
                app.session.undo()
            }
            // -testSeekAfter 7.5: then moves the playhead there (to look at the take).
            if defaults.object(forKey: "testSeekAfter") != nil {
                try? await Task.sleep(for: .seconds(1))
                app.session.seek(to: defaults.double(forKey: "testSeekAfter"))
            }
        }
    }

    /// Splitting a voiceover, its Voice Clean-up, the transcript showing its words.
    private static func applyVoiceover(_ app: AppState, _ defaults: UserDefaults) async {
        // -testSplitItem 6: selects the first item on a sound layer (e.g. a voiceover just
        // recorded) and splits it at 6 s, as S does; -testSplitDelete then deletes the part after.
        if defaults.object(forKey: "testSplitItem") != nil,
           let item = app.session.video.layers.first(where: { $0.kind.isAudio })?.items.first {
            app.session.selection = .item(item.id)
            app.session.seek(to: defaults.double(forKey: "testSplitItem"))
            try? await Task.sleep(for: .milliseconds(300))
            app.session.splitAtPlayhead()
            if defaults.bool(forKey: "testSplitDelete") { app.session.deleteSelection() }
        }
        // -testVoiceoverStudio YES: selects the first sound on a sound layer (e.g. a voiceover)
        // and switches Voice Clean-up on for its recording, as the inspector's Voice section does.
        if defaults.bool(forKey: "testVoiceoverStudio"),
           let layer = app.session.video.layers.first(where: { $0.kind == .sound }), let item = layer.items.first,
           case .media(let id, _) = item.content {
            app.session.selection = .item(item.id)
            app.session.setVoiceCleanup(id, VoiceCleanup(noiseRemoval: VoiceCleanup.defaultStrength))
        }
        // -testTranscriptLayer Voiceover: the transcript shows that layer's words (as the
        // header's Words from menu does). -testCutTranscriptWords "2,4": then selects words
        // 2…4 of the transcript and deletes them.
        if let name = defaults.string(forKey: "testTranscriptLayer") {
            app.session.setTranscriptLayer(app.session.video.layers.first { $0.name == name })
            if let n = defaults.string(forKey: "testCutTranscriptWords")?.split(separator: ",").compactMap({ Int($0) }), n.count == 2 {
                let ids = app.session.scriptTokens.compactMap { t -> WordID? in if case .word(let id, _, _) = t { id } else { nil } }
                if n[1] < ids.count {
                    app.session.selection = .words(from: ids[n[0]], through: ids[n[1]])
                    app.session.deleteSelection()
                }
            }
            // -testCaptionTranscriptWords "0,12": selects those words and presses C.
            if let n = defaults.string(forKey: "testCaptionTranscriptWords")?.split(separator: ",").compactMap({ Int($0) }), n.count == 2 {
                let words = app.session.scriptTokens.compactMap { t -> (WordID, Double)? in
                    if case .word(let id, _, let time) = t { (id, time.start) } else { nil }
                }
                if n[1] < words.count {
                    app.session.selection = .words(from: words[n[0]].0, through: words[n[1]].0)
                    app.session.addCaptionsToSelection()
                    app.session.seek(to: words[n[0]].1 + 1)
                }
            }
        }
    }

    /// Markers, a new empty project, the command bar and AI, scene combos.
    private static func applyMarkersAndAgents(_ app: AppState, _ defaults: UserDefaults) async {
        // -testMarkers "5|title: Hello;12|rock intro here": drops markers with those notes.
        // -testRunMarkers YES then runs them; -testMarkerSheet YES opens M's note sheet.
        for spec in (defaults.string(forKey: "testMarkers") ?? "").split(separator: ";") {
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let t = Double(parts[0]) else { continue }
            app.session.perform(.addMarker(app.session.videoID, Marker(at: app.session.resolved.anchor(at: t), note: parts[1])),
                                label: "Add marker")
        }
        if defaults.bool(forKey: "testRunMarkers") { app.session.runMarkers() }
        if defaults.bool(forKey: "testMarkerSheet") { app.session.seek(to: 8); app.session.addMarkerAtPlayhead() }
        // -testBrollSearch "baby crying" [-testBrollSearchAt 12] [-testBrollSearchPick 0]: the same
        // for B-roll (with -PixabayURL pointing at a stand-in server).
        if defaults.string(forKey: "testBrollSearch") != nil {
            app.session.openBrollSearch(at: Double(defaults.string(forKey: "testBrollSearchAt") ?? ""))
        }
        // -testAnimate "a bar chart…" -testAnimateAt 80-86 [-testAnimatePlacement "full screen"]
        // [-testAnimateMake YES]: opens the Animate sheet over those seconds, filled in, and makes
        // it (with -AssistantURL pointing at a stand-in AI).
        if defaults.string(forKey: "testAnimate") != nil, let at = defaults.string(forKey: "testAnimateAt") {
            let t = at.split(separator: "-").compactMap { Double($0) }
            if t.count == 2 { app.session.animateRequest = AnimateRequest(range: TimeRange(t[0], t[1])) }
        }
        // -testAnimationPlan "mostly full screen" [-testAnimationPlanMake YES]: opens Plan
        // Animations, asks for a plan with that guidance, and makes it once it's back (with
        // -AssistantURL pointing at a stand-in AI).
        if defaults.string(forKey: "testAnimationPlan") != nil { app.session.openAnimationPlan() }
        // -testAudioSearch "whoosh" [-testAudioSearchKind sound] [-testAudioSearchAt 12]
        // [-testAudioSearchPick 0]: opens Insert Music… (or Sound Effect…) there and searches.
        if defaults.string(forKey: "testAudioSearch") != nil {
            app.session.openAudioSearch(defaults.string(forKey: "testAudioSearchKind") == "sound" ? .soundEffect : .music,
                                        at: Double(defaults.string(forKey: "testAudioSearchAt") ?? ""))
        }
        // -testAddToTimeline "Take 2" [-testAddToTimelineAt 12] [-testAddToTimelineAs layer]: what
        // the sidebar's right-click ▸ Add to Timeline does (as a scene unless "layer").
        if let name = defaults.string(forKey: "testAddToTimeline"),
           let source = app.session.project.sources.first(where: { $0.name == name }) {
            app.session.seek(to: Double(defaults.string(forKey: "testAddToTimelineAt") ?? "") ?? app.session.resolved.duration)
            app.session.addToTimeline(source, asScene: defaults.string(forKey: "testAddToTimelineAs") != "layer")
        }
        // -testLayout "Screen + circle": uses that library layout on the selected camera (e.g.
        // one just added with -testAddToTimeline … -testAddToTimelineAs layer), or else on the
        // camera of the newest take in the video (playhead 1 s into it), as clicking it in Layouts does.
        if let name = defaults.string(forKey: "testLayout"), let layout = CameraLayoutLibrary.layout(named: name) {
            try? await Task.sleep(for: .seconds(1))
            let added = defaults.string(forKey: "testAddToTimeline").flatMap { name in
                app.session.video.layers.flatMap(\.items).last { item in
                    if case .media(let id, _) = item.content { app.session.project.source(id)?.name == name } else { false }
                }
            }
            if let added {
                app.session.selection = .item(added.id)
                app.session.seek(to: (app.session.resolved.itemTimes[added.id]?.start ?? 0) + 1)
            } else if let t = app.session.takes.lazy.compactMap({ app.session.firstTime(of: $0) }).first {
                app.session.seek(to: t + 1)
            }
            app.session.applyLayout(layout)
        }
        // -testSeek 66 [-testVideo "name"]: moves the playhead there once the project has loaded (to
        // screenshot a moment), in the video whose name contains that (e.g. an AI-edited copy).
        if defaults.object(forKey: "testSeek") != nil {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            if let name = defaults.string(forKey: "testVideo"), let v = app.session.videos.first(where: { $0.name.contains(name) }) {
                app.session.switchVideo(v.id)
                for _ in 0..<60 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(0.5)) }
                try? await Task.sleep(for: .seconds(3))   // its player is made again first
            }
            app.session.seek(to: defaults.double(forKey: "testSeek"))
        }
        // -testPlayFrames 14,8,~/tmp/frames.txt: plays from 14 s for 8 s (three times) and
        // writes where the picture stalled (PlaybackProbe).
        if let spec = defaults.string(forKey: "testPlayFrames") {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            await PlaybackProbe.run(app.session, spec: spec)
        }
        // -testUpdateSkill show|ask (after -testSeek 0 -testVideo "name"): opens Update Skill from My
        // Changes for the open video; "ask" also asks Claude straight away (uses the real API key).
        if defaults.string(forKey: "testUpdateSkill") != nil {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            try? await Task.sleep(for: .seconds(4))   // after -testSeek has switched videos
            app.session.updatingSkill = true
        }
        // -testEditWithSkill "Talking-head monologue" [-testAssistantLog file.txt]: edits the open video
        // with that skill, as Edit Whole Video with AI does (uses the real API key: it costs), and
        // writes the steps, Claude's answer, any error and the cost to the file when it's done.
        if let skill = defaults.string(forKey: "testEditWithSkill") {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.editWithSkill(skill)
            await writeAssistantLog(app, defaults)
        }
        // -testRenameTake "Take 1=Intro": renames that take as Rename… in the Takes list does.
        if let spec = defaults.string(forKey: "testRenameTake")?.split(separator: "=", maxSplits: 1), spec.count == 2,
           let take = app.session.takes.first(where: { $0.name == spec[0] }) {
            app.session.renameTake(take, to: String(spec[1]))
        }
        // -testTeleprompter "script" [-testTeleprompterHeard "words said"]: shows the teleprompter
        // with that script (saved with the project), without the recorder or its camera, and
        // follows those words as if heard. (No microphone, so speech recognition isn't asked for.)
        if let script = defaults.string(forKey: "testTeleprompter") {
            let prompter = app.session.recorder.prompter
            prompter.hasMicrophone = false
            prompter.pace = .voice
            prompter.wanted = true
            prompter.recorderOpened(package: app.session.packageURL)
            prompter.setText(script.replacingOccurrences(of: "\\n", with: "\n"))
            prompter.isEditing = false
            if let heard = defaults.string(forKey: "testTeleprompterHeard") {
                prompter.heard(heard.split(separator: " ").map(String.init))
            }
        }
        // -testImageSearch "devil" [-testImageSearchAt 12]: opens Insert Image… there and searches.
        if defaults.string(forKey: "testImageSearch") != nil {
            app.session.openImageSearch(at: defaults.object(forKey: "testImageSearchAt") as? Double ?? Double(defaults.string(forKey: "testImageSearchAt") ?? ""))
        }
        // -testNewEmptyProject "My talk": File ▸ New Project… with that name. -testAddVideo file
        // then adds a video to it (as Add Video… would).
        if let name = defaults.string(forKey: "testNewEmptyProject") {
            app.newEmptyProject(named: name)
            if let path = defaults.string(forKey: "testAddVideo") {
                await app.add([URL(fileURLWithPath: (path as NSString).expandingTildeInPath)])
            }
        }
        // -testCommandBar YES: opens the command bar (⌘K).
        if defaults.bool(forKey: "testCommandBar") { app.session.commandBarShown = true }
        // -testAsk "put logo512 in the bottom right…": types that into the command bar (⌘K).
        // With -AssistantURL, a stand-in server answers instead of Claude (or OpenAI, with
        // -AIProvider openai -OpenAIModel <id>). -testAssistantLog file.txt writes the run's steps.
        if let ask = defaults.string(forKey: "testAsk") {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.commandBarShown = true
            app.session.assistant.start(ask, session: app.session)
            await writeAssistantLog(app, defaults)
        }
        // -testSceneCombo "15|Intro|45": ⇧-clicks the scene at 15 s and every layer item,
        // saves them as the combo "Intro", and inserts it with the playhead at 45 s.
        if let spec = defaults.string(forKey: "testSceneCombo")?.split(separator: "|").map(String.init), spec.count == 3,
           let at = Double(spec[0]), let to = Double(spec[2]) {
            for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            app.session.select(items: Set(app.session.video.layers.flatMap(\.items).map(\.id)))
            app.session.toggleSceneSelected(at: at)
            app.session.saveSelectionAsCombo(named: spec[1])
            app.session.selection = .none
            app.session.seek(to: to)
            if let combo = ComboStore.shared.combos.last { app.session.insertCombo(combo.id) }
        }
    }

    /// -testAssistantLog file.txt: when the assistant's run ends, writes its steps, answer, any
    /// error and the cost to the file.
    private static func writeAssistantLog(_ app: AppState, _ defaults: UserDefaults) async {
        guard let path = defaults.string(forKey: "testAssistantLog") else { return }
        let run = app.session.assistant
        while run.isRunning { try? await Task.sleep(for: .seconds(1)) }
        let text = "steps:\n" + run.steps.map { "  " + $0 }.joined(separator: "\n")
            + "\n\nreply:\n\(run.reply ?? "-")\n\nerror: \(run.error ?? "-")\ncost: \(String(format: "%.3f", run.cost)) USD\n"
        try? text.write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
    }

    /// Caption boxes, the end card, chapters, media selection, captions and subtitles.
    private static func applyCaptions(_ app: AppState, _ defaults: UserDefaults) async {
        // -testCaptionBox "0.3,0.4": selects the first captions item and gives it a box that
        // wide (fraction of the frame) centred at that x, as dragging its sides does.
        if let v = defaults.string(forKey: "testCaptionBox")?.split(separator: ",").compactMap({ Double($0) }), v.count == 2,
           let item = app.session.video.layers.flatMap(\.items).first(where: { if case .captions = $0.content { true } else { false } }) {
            app.session.updateCaptions(item.id, label: "Caption width") { c, changed in
                c.style.maxWidth = v[1]
                changed.transform.x = v[0]
            }
            app.session.selection = .item(item.id)
            if let r = app.session.resolved.itemTimes[item.id] { app.session.seek(to: r.start + 2) }
        }
        // -testCaptionLook "Manrope,-0.6,box,underline,grow": selects the first captions item and
        // gives it that font and weight, word by word, with those spoken-word effects.
        if let parts = defaults.string(forKey: "testCaptionLook")?.split(separator: ",").map(String.init), parts.count >= 2,
           let item = app.session.video.layers.flatMap(\.items).first(where: { if case .captions = $0.content { true } else { false } }) {
            app.session.updateCaptions(item.id, label: "Caption look") { c, _ in
                c.style.font = parts[0]
                c.style.weight = Double(parts[1]) ?? c.style.weight
                c.style.mode = .wordByWord
                if parts.contains("box") { c.style.wordBoxColor = "#FFD60A"; c.style.highlightColor = "#000000" }
                c.style.wordUnderline = parts.contains("underline")
                c.style.wordGrow = parts.contains("grow")
            }
            app.session.selection = .item(item.id)
            if let r = app.session.resolved.itemTimes[item.id] { app.session.seek(to: r.start + 1.2) }
        }
        // -testInsertEndCard YES: puts the playhead at the end and inserts the "End Card" combo.
        if defaults.bool(forKey: "testInsertEndCard"),
           let card = ComboStore.shared.combos.first(where: { $0.name == EndCard.comboName }) {
            app.session.selection = .none
            app.session.seek(to: app.session.resolved.duration)
            app.session.insertCombo(card.id)
            app.session.seek(to: app.session.resolved.duration - 2)
        }
        // -testChaptersTo file.txt: writes the chapters (as copied) to a file, so testing
        // doesn't overwrite the clipboard.
        if let path = defaults.string(forKey: "testChaptersTo") {
            let list = app.session.chapters
            let text = Chapters.text(list, duration: app.session.duration) + "\n---\n"
                + Chapters.problems(list, duration: app.session.duration).joined(separator: "\n")
            try? text.write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
        }
        // -testSelectMedia YES: select the first video or image on a layer (and show its frame).
        if defaults.bool(forKey: "testSelectMedia"), let item = app.session.video.layers.flatMap(\.items).first(where: {
            if case .media = $0.content { true } else { false } }) {
            app.session.selection = .item(item.id)
            if let t = app.session.resolved.itemTimes[item.id]?.start { app.session.seek(to: t + 2) }
        }
        // -testLayerKenBurns "panRight,1.4[,0.9]": gives the first image or video on a picture layer that
        // Ken Burns (inspector ▸ Animation), selects it and moves the playhead to that point of it (0…1).
        if let parts = defaults.string(forKey: "testLayerKenBurns")?.split(separator: ","), let first = parts.first,
           let kind = KenBurns.Kind(rawValue: String(first)),
           var item = app.session.video.layers.filter({ !$0.kind.isAudio }).flatMap(\.items).first(where: {
               if case .media = $0.content { true } else { false } }) {
            let id = item.id
            app.session.selection = .item(id)
            item.kenBurns = KenBurns(kind: kind, amount: parts.count > 1 ? Double(parts[1]) ?? 1.2 : 1.2)
            app.session.updateItem(item, label: "Ken Burns")
            if parts.count > 2, let at = Double(parts[2]), let span = app.session.resolved.itemTimes[id] {
                app.session.seek(to: span.start + (span.end - span.start) * at)
            }
        }
        // -testArrowKeys "123,123,125S": after -testSelectMedia, presses ← ← ⇧↓ (key codes; S = with
        // ⇧) as real key events in this app, so the arrow-key nudge is tested the way a press goes.
        if let keys = defaults.string(forKey: "testArrowKeys"), let window = NSApp.windows.first(where: { $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
            for key in keys.split(separator: ",") {
                let shift = key.hasSuffix("S")
                guard let code = UInt16(key.trimmingCharacters(in: CharacterSet(charactersIn: "S"))) else { continue }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? [.shift, .function] : [.function],
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, characters: "", charactersIgnoringModifiers: "",
                                                    isARepeat: false, keyCode: code) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
        }
        // -testCaptions 5,40[,en|cs]: captions (or English / Czech subtitles) on kept words 5…40, once
        // the transcript is there; -captionStyle "Bold pop" picks the style.
        // -testSubtitles 5,40: English subtitles on those words too.
        for (key, english) in [("testCaptions", false), ("testSubtitles", true)] {
            guard let spec = defaults.string(forKey: key)?.split(separator: ","), spec.count >= 2,
                  let a = Int(spec[0]), let b = Int(spec[1]) else { continue }
            let translate = english || spec.count > 2
            let language: Language = spec.count > 2 && spec[2] == "cs" ? .cs : .en
            for _ in 0..<240 where app.session.resolved.keptWords.count <= b { try? await Task.sleep(for: .seconds(1)) }
            let words = app.session.resolved.keptWords
            guard b < words.count else { continue }
            if let name = defaults.string(forKey: "captionStyle"), !english {
                CaptionLibrary.setDefault(name, translated: translate, short: false)
            }
            app.session.selection = .words(from: words[a], through: words[b])
            app.session.addCaptionsToSelection(translateTo: translate ? language : nil)
            if let t = app.session.resolved.wordTimes[words[a]]?.start { app.session.seek(to: t + 1.5) }
        }
        // -testSubtitleText "3|Hello, I wanted to talk today": makes the first captions item
        // English subtitles (without running the translator) and types that English for the
        // sentence at 3 s, as in the inspector; selects the item there.
        if let spec = defaults.string(forKey: "testSubtitleText")?.split(separator: "|", maxSplits: 1).map(String.init),
           spec.count == 2, let t = Double(spec[0]) {
            for _ in 0..<60 where app.session.video.layers.allSatisfy({ $0.kind != .caption }) { try? await Task.sleep(for: .seconds(1)) }
            if let item = app.session.video.layers.first(where: { $0.kind == .caption })?.items.first,
               case .captions(var c) = item.content {
                c.translateTo = .en
                let found = CaptionCues.sentence(at: t, item: item, captions: c, resolved: app.session.resolved, project: app.session.project)
                app.session.updateCaptions(item.id, label: "Test") { cc, _ in cc.translateTo = .en }
                if let found { app.session.setTranslation(item.id, spoken: found.sentence.text, to: spec[1]) }
                app.session.selection = .item(item.id)
                app.session.seek(to: t)
            }
        }
    }

    /// Voice cleanup, background blur, title width, picture delay, evening out loudness.
    private static func applyLookAndSound(_ app: AppState, _ defaults: UserDefaults) async {
        // -testVoice "0.9,1": Voice Clean-up at 90% and the compressor on for the first recording.
        if let v = defaults.string(forKey: "testVoice")?.split(separator: ",").compactMap({ Double($0) }), v.count == 2,
           let source = app.session.project.sources.first(where: { !$0.isBlank }) {
            app.session.setVoiceCleanup(source.id, VoiceCleanup(noiseRemoval: v[0], compress: v[1] > 0))
        }
        // -testBlur 10: background blur on every scene, at that strength.
        if defaults.object(forKey: "testBlur") != nil {
            app.session.setAllScenesBlur(Blur(radius: defaults.double(forKey: "testBlur")))
        }
        // -testTitleWidth 0.3: the first title gets a box 30% of the frame wide, and is
        // selected with the playhead in it.
        if defaults.object(forKey: "testTitleWidth") != nil {
            let s = app.session
            if var title = s.video.layers.flatMap(\.items).first(where: { if case .title = $0.content { true } else { false } }) {
                title.titleWidth = defaults.double(forKey: "testTitleWidth")
                s.updateItem(title, label: "Title width")
                s.selection = .item(title.id)
                if let t = s.resolved.itemTimes[title.id] { s.seek(to: t.start + min(1.5, t.duration / 2)) }
            }
        }
        // -testLayerBlur 10: background blur on every camera video on a layer, at that strength.
        if defaults.object(forKey: "testLayerBlur") != nil {
            let s = app.session
            let ops: [EditOperation] = s.video.layers.flatMap(\.items).compactMap { item in
                guard case .media(let id, _) = item.content, s.project.source(id)?.kind.canBlurBackground == true else { return nil }
                var copy = item
                copy.blur = Blur(radius: defaults.double(forKey: "testLayerBlur"))
                return .updateItem(s.videoID, copy)
            }
            if !ops.isEmpty { s.perform(ops, label: "Blur background") }
            // Select the (last) blurred one and show a moment of it.
            if case .updateItem(_, let item)? = ops.last {
                s.selection = .item(item.id)
                if let t = s.resolved.itemTimes[item.id]?.start { s.seek(to: t + 20) }
            }
        }
        // -testPictureDelay 0.3: "Fix sync" on the first recording (its picture 0.3 s late).
        if defaults.object(forKey: "testPictureDelay") != nil,
           let source = app.session.project.sources.first(where: { !$0.isBlank }) {
            app.session.setPictureDelay(source.id, defaults.double(forKey: "testPictureDelay"))
        }
        // -testEvenOut YES: Even Out Scene Loudness (after the scene changes above).
        if defaults.bool(forKey: "testEvenOut") {
            app.session.evenOutScenes()
            for _ in 0..<120 where app.session.levellingScenes { try? await Task.sleep(for: .seconds(0.5)) }
        }
    }

    /// Exports once everything above (voice copies, faces, blur outlines) is ready.
    private static func applyExport(_ app: AppState, _ defaults: UserDefaults) async {
        // -testExportPanel YES: opens the Export popover (to see its subtitle languages).
        if defaults.bool(forKey: "testExportPanel") {
            try? await Task.sleep(for: .seconds(1))
            app.session.showExportPanel = true
        }
        if let path = defaults.string(forKey: "exportTo") {
            try? await Task.sleep(for: .seconds(1))
            // Wait for Voice Clean-up copies to be ready.
            for _ in 0..<300 where !app.session.cleaningVoice.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            // …and for the speaker's face to be found (a Short that follows it).
            for _ in 0..<900 where !app.session.findingFaces.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            // …and for background blur's outlines.
            for _ in 0..<1800 where app.session.blurStillPreparing { try? await Task.sleep(for: .seconds(1)) }
            let codec = ExportCodec(rawValue: defaults.string(forKey: "exportCodec") ?? "") ?? .h264
            // -exportSubtitleLanguages cs,es: translated subtitle files too.
            let languages = (defaults.string(forKey: "exportSubtitleLanguages") ?? "").split(separator: ",")
                .compactMap { SubtitleLanguage.choice(String($0)) }
            app.session.export(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath),
                               codec: codec, subtitles: true, languages: languages)
        }
    }

    static func apply(to window: NSWindow?) {
        let defaults = UserDefaults.app
        if let size = defaults.string(forKey: "windowSize")?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2, let window {
            window.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        switch defaults.string(forKey: "appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }
}
#endif
