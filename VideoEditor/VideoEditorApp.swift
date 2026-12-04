import SwiftUI
import CoreText
import AppKit
import EditorCore
import UniformTypeIdentifiers

@main
struct VideoEditorApp: App {
    /// The open project. Starts with the last project used, or the sample.
    @State private var app = AppState()

    var body: some Scene {
        WindowGroup {
            Group {
                if AppState.isRunningTests {
                    // Running the unit tests: no editor (its panes would save their sizes in
                    // Adam's real settings, which AppKit writes to directly).
                    Text("Running tests…")
                } else if app.showingHome {
                    // All projects (the house button in the toolbar).
                    HomeView()
                } else {
                    EditorRootView(session: app.session)
                        // A new session (another project) rebuilds the whole window content.
                        .id(ObjectIdentifier(app.session))
                }
            }
                .frame(minWidth: 1200, minHeight: 760)
                .environment(app)
                .modifier(NewProjectPrompt(app: app))
                // A click on a project link (sharpee://open?...) opens that project in this
                // window rather than a new one.
                .onOpenURL { app.openLink($0.absoluteString) }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                // Drop recordings anywhere on the window to add them (or start a project).
                .dropDestination(for: URL.self) { urls, _ in
                    let media = urls.filter { url in
                        MediaFiles.importTypes.contains { (UTType(filenameExtension: url.pathExtension) ?? .data).conforms(to: $0) }
                    }
                    guard !media.isEmpty, !app.showingHome else { return false }   // (home: a new project)
                    Task { await app.add(media) }
                    return true
                }
        }
        .defaultSize(width: 1512, height: 982)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            FileCommands(app: app)
            EditorCommands(session: app.session)
        }
        Settings { SettingsView() }
    }
}

/// The window content: the split layout, the toolbar and the error alert.
struct EditorRootView: View {
    @Bindable var session: EditorSession
    @Environment(AppState.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        EditorSplitView(session: session)
            .ignoresSafeArea(.container, edges: .bottom)
            .toolbar { EditorToolbar(session: session) }
            .comboPrompt(session)
            .markerNoteSheet(session)
            .modifier(RenameProjectPrompt(session: session))
            .modifier(VideoPrompts(session: session))
            .onAppear {
                // Wait a moment so this runs after macOS restores the saved window frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    LaunchOptions.apply(to: NSApp.windows.first { $0.isVisible })
                    LaunchOptions.applyMedia(app)
                    // -testSettings YES: opens the Settings window (for screenshots).
                    if UserDefaults.app.bool(forKey: "testSettings") { openSettings() }
                }
            }
            .alert("Export finished", isPresented: Binding(get: { session.exportedFile != nil },
                                                           set: { if !$0 { session.exportedFile = nil } })) {
                Button("Show in Finder") {
                    if let url = session.exportedFile { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    session.exportedFile = nil
                }
                Button("OK", role: .cancel) { session.exportedFile = nil }
            } message: {
                Text(session.exportedFile?.lastPathComponent ?? "")
            }
            .alert(session.notice?.title ?? "", isPresented: Binding(get: { session.notice != nil },
                                                                   set: { if !$0 { session.notice = nil } })) {
                Button("OK") { session.notice = nil }
            } message: {
                Text(session.notice?.text ?? "")
            }
            .alert("A recording didn't finish", isPresented: Binding(get: { !session.unplacedRecordings.isEmpty },
                                                                  set: { if !$0 { session.unplacedRecordings = [] } })) {
                Button("Add It at the End") { session.addUnplacedRecordings() }
                Button("Leave It in the Folder", role: .cancel) { session.unplacedRecordings = [] }
            } message: {
                Text("\(session.unplacedRecordings.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: ", ")) was being recorded when the app stopped. Everything up to the last couple of seconds is saved.")
            }
            .alert("Can't do that", isPresented: Binding(get: { session.lastError != nil },
                                                         set: { if !$0 { session.lastError = nil } })) {
                Button("OK") { session.lastError = nil }
            } message: {
                Text(session.lastError ?? "")
            }
    }
}

/// File menu: new project, add video, open.
struct FileCommands: Commands {
    let app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Projects") { app.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Button("New Project…") { app.namingNewProject = true }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Project from Video…") { app.newProjectFromVideo() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Add Video…") { app.addVideo() }
                .keyboardShortcut("i", modifiers: .command)
            Divider()
            Button("Open Project…") { app.openProjectPanel() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Open Sample Project") { app.openSample() }
            Divider()
            Button("Rename Project…") { app.session.renamingProject = true }
                .disabled(!app.hasRealProject || app.showingHome)
            // A sharpee:// link to this project and video, e.g. to give an AI agent.
            Button("Copy Project Link") { app.copyProjectLink() }
                .disabled(!app.hasRealProject || app.showingHome)
        }
    }
}

/// Menu-bar commands and their shortcuts (handoff §8). Single-key shortcuts that must not fire
/// while typing (S, J, K, L, Delete…) are handled by the transcript and timeline views instead.
struct EditorCommands: Commands {
    let session: EditorSession

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Button("Export…") { session.showExportPanel = true }
                .keyboardShortcut("e", modifiers: .command)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(session.editor.undoLabel.map { "Undo \($0)" } ?? "Undo") { session.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!session.editor.canUndo)
            Button("Redo") { session.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!session.editor.canRedo)
        }
        CommandMenu("Edit Video") {
            Button("Transcribe Again") { session.transcribeAgain() }
                .disabled(!session.canTranscribeAgain)
            Button("Apply Vocabulary Fixes") { session.applyVocabularyFixes() }
            Divider()
            Button("Split at Playhead") { session.splitAtPlayhead() }
            Divider()
            // Captions (QUICK-004) and translated subtitles (CAP-005). C is handled by the
            // transcript view, so typing a "c" elsewhere never adds captions.
            Button("Add Captions to Selection (C)") { session.addCaptionsToSelection() }
                .disabled(!session.canAddCaptions)
            Button("Add English Subtitles to Selection") { session.addCaptionsToSelection(translateTo: .en) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!session.canAddCaptions)
            Button("Caption Whole Video") { session.addCaptionsToWholeVideo() }
                .disabled(!session.hasWords)
            Button("English Subtitles for Whole Video") { session.addCaptionsToWholeVideo(translateTo: .en) }
                .disabled(!session.hasWords)
            Divider()
            // Over the selected words, or at the playhead. T is handled by the transcript and
            // timeline views, like C.
            Button("Add Title (T)") { session.addTitle() }
                .disabled(!session.canAddTitle)
            Divider()
            // Markers with instructions (FLOW-002). M is handled by the transcript and
            // timeline views, like T.
            Button("Add Marker (M)") { session.addMarkerAtPlayhead() }
            Button(session.markersToDo == 0 ? "Run Markers" : "Run \(session.markersToDo) Markers") { session.runMarkers() }
                .disabled(session.markersToDo == 0 || session.assistant.isRunning)
            Button("Clear Done Markers") { session.clearDoneMarkers() }
                .disabled(!session.video.markers.contains { $0.status == .done })
            // The sound of the selected words or stretch (AUD-001).
            Button("Mute Selection") { session.setSelectionVolume(0) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!session.canSetSelectionVolume)
            Menu("Selection Volume") {
                ForEach(EditorSession.volumeChoices.filter { $0 > 0 }, id: \.self) { v in
                    Button(EditorSession.volumeTitle(v)) { session.setSelectionVolume(v) }
                }
            }
            .disabled(!session.canSetSelectionVolume)
            Button("Even Out Scene Loudness") { session.evenOutScenes() }
                .disabled(session.levellingScenes || session.resolved.sceneStarts.isEmpty)
            // Z is handled by the transcript and timeline views, like T and C.
            Button("Zoom Scene at Playhead (Z)") { session.toggleZoomAtPlayhead() }
                .disabled(session.sceneAtPlayhead == nil)
            Divider()
            Button("Save Selection as Combo…") { session.askToSaveCombo() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!session.canCopyItems)
            Button("Insert Combo… (;)") { session.comboPaletteShown = true }
            Menu("Insert Combo") {
                let combos = ComboStore.shared.combos
                if combos.isEmpty { Text("No combos yet") }
                ForEach(Array(combos.enumerated()), id: \.element.id) { i, combo in
                    if i < 9 {
                        Button(combo.name) { session.insertCombo(combo.id) }
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
                    } else {
                        Button(combo.name) { session.insertCombo(combo.id) }
                    }
                }
            }
            Divider()
            Button("Bring Layer Forward") { session.moveSelectedLayer(.forward) }
                .keyboardShortcut("]", modifiers: .shift)
            Button("Send Layer Backward") { session.moveSelectedLayer(.backward) }
                .keyboardShortcut("[", modifiers: .shift)
            Button("Bring Layer to Front") { session.moveSelectedLayer(.toFront) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Send Layer to Back") { session.moveSelectedLayer(.toBack) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Toggle Library") { session.libraryVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button("Toggle Inspector") { session.inspectorVisible.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Toggle Transcript / Timeline Focus") {
                session.focusedPane = session.focusedPane == .transcript ? .timeline : .transcript
            }
            .keyboardShortcut("`", modifiers: .control)
        }
    }
}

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
            for layer in app.session.video.layers where layer.kind.isAudio {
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
            // with an image copied. (Never the real clipboard: that's Adam's.)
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
            // -testListDevices file.txt: writes the cameras and microphones the recorder offers
            // (listing doesn't open them, so no permission is needed).
            if let path = defaults.string(forKey: "testListDevices") {
                let d = CaptureDevices()
                let text = "cameras:\n" + d.cameras.map { "  " + $0.name }.joined(separator: "\n")
                    + "\nmicrophones:\n" + d.microphones.map { "  " + $0.name }.joined(separator: "\n")
                try? text.write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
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
            if let spec = defaults.string(forKey: "testRecordFake") {
                let steps = spec.split(separator: ",").compactMap { Double($0) }
                await app.session.recorder.testRecord(steps, session: app.session)
                // -testSeekAfter 7.5: then moves the playhead there (to look at the take).
                if defaults.object(forKey: "testSeekAfter") != nil {
                    try? await Task.sleep(for: .seconds(1))
                    app.session.seek(to: defaults.double(forKey: "testSeekAfter"))
                }
            }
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
            // and switches Studio Sound on for its recording, as the inspector's Voice section does.
            if defaults.bool(forKey: "testVoiceoverStudio"),
               let layer = app.session.video.layers.first(where: { $0.kind == .sound }), let item = layer.items.first,
               case .media(let id, _) = item.content {
                app.session.selection = .item(item.id)
                app.session.setVoiceCleanup(id, VoiceCleanup(studioSound: VoiceCleanup.defaultStrength))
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
            // With -AssistantURL, a stand-in server answers instead of Claude.
            if let ask = defaults.string(forKey: "testAsk") {
                for _ in 0..<120 where app.session.resolved.keptWords.isEmpty { try? await Task.sleep(for: .seconds(1)) }
                app.session.commandBarShown = true
                app.session.assistant.start(ask, session: app.session)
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
            // -testCaptions 5,40[,en]: captions (or English subtitles) on kept words 5…40, once
            // the transcript is there; -captionStyle "Bold pop" picks the style.
            // -testSubtitles 5,40: English subtitles on those words too.
            for (key, english) in [("testCaptions", false), ("testSubtitles", true)] {
                guard let spec = defaults.string(forKey: key)?.split(separator: ","), spec.count >= 2,
                      let a = Int(spec[0]), let b = Int(spec[1]) else { continue }
                let translate = english || spec.count > 2
                for _ in 0..<240 where app.session.resolved.keptWords.count <= b { try? await Task.sleep(for: .seconds(1)) }
                let words = app.session.resolved.keptWords
                guard b < words.count else { continue }
                if let name = defaults.string(forKey: "captionStyle"), !english {
                    CaptionLibrary.setDefault(name, translated: translate)
                }
                app.session.selection = .words(from: words[a], through: words[b])
                app.session.addCaptionsToSelection(translateTo: translate ? .en : nil)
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
            // -testVoice "0.9,1": Studio Sound at 90% and the compressor on for the first recording.
            if let v = defaults.string(forKey: "testVoice")?.split(separator: ",").compactMap({ Double($0) }), v.count == 2,
               let source = app.session.project.sources.first(where: { !$0.isBlank }) {
                app.session.setVoiceCleanup(source.id, VoiceCleanup(studioSound: v[0], compress: v[1] > 0))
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
            if let path = defaults.string(forKey: "exportTo") {
                try? await Task.sleep(for: .seconds(1))
                // Wait for Studio Sound copies to be ready.
                for _ in 0..<300 where !app.session.cleaningVoice.isEmpty { try? await Task.sleep(for: .seconds(1)) }
                // …and for the speaker's face to be found (a Short that follows it).
                for _ in 0..<900 where !app.session.findingFaces.isEmpty { try? await Task.sleep(for: .seconds(1)) }
                // …and for background blur's outlines.
                for _ in 0..<1800 where app.session.blurStillPreparing { try? await Task.sleep(for: .seconds(1)) }
                let codec = ExportCodec(rawValue: defaults.string(forKey: "exportCodec") ?? "") ?? .h264
                app.session.export(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath),
                                   codec: codec, subtitles: true)
            }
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


/// The Rename Project prompt in the editor (toolbar ▸ project name ▸ Rename Project…, or
/// File ▸ Rename Project…). The project's folder is renamed too; it stays open.
struct RenameProjectPrompt: ViewModifier {
    @Bindable var session: EditorSession
    @Environment(AppState.self) private var app
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Project", isPresented: $session.renamingProject) {
                TextField("Name", text: $name)
                Button("Rename") {
                    guard let url = session.packageURL else { return }
                    do { try app.renameProject(at: url, to: name) }
                    catch { session.lastError = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its folder in Finder gets the new name too.")
            }
            .onChange(of: session.renamingProject) { if session.renamingProject { name = session.project.name } }
    }
}


/// New Project: asks for a name, then makes the empty project and opens it.
struct NewProjectPrompt: ViewModifier {
    @Bindable var app: AppState
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("New Project", isPresented: $app.namingNewProject) {
                TextField("Name", text: $name)
                Button("Create") { app.newEmptyProject(named: name) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Then drop videos in, choose Add Video… (⌘I), or record with your camera.")
            }
            .onChange(of: app.namingNewProject) { if app.namingNewProject { name = app.suggestedProjectName } }
    }
}
