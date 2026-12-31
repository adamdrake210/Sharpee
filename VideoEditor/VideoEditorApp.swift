import SwiftUI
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
                    // the user's real settings, which AppKit writes to directly).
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
                .modifier(ProjectMovePrompt(app: app))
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
    /// ← → ↑ ↓ move the selected picture a little.
    @State private var arrows = ArrowNudgeMonitor()

    var body: some View {
        EditorSplitView(session: session)
            .ignoresSafeArea(.container, edges: .bottom)
            .toolbar { EditorToolbar(session: session) }
            .comboPrompt(session)
            .markerNoteSheet(session)
            .modifier(RenameProjectPrompt(session: session))
            .modifier(VideoPrompts(session: session))
            .modifier(ImageSearchPrompt(session: session))
            .modifier(BrollSearchPrompt(session: session))
            .modifier(AnimatePrompt(session: session))
            .modifier(AnimationPlanPrompt(session: session))
            .modifier(AudioSearchPrompt(session: session))
            .onAppear { arrows.start(session) }
            .onDisappear { arrows.stop() }
            .onAppear {
                // Wait a moment so this runs after macOS restores the saved window frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    #if DEBUG     // test switches (Testing/LaunchOptions.swift)
                    LaunchOptions.apply(to: NSApp.windows.first { $0.isVisible })
                    LaunchOptions.applyMedia(app)
                    // -testSettings YES: opens the Settings window (for screenshots).
                    if UserDefaults.app.bool(forKey: "testSettings") { openSettings() }
                    #endif
                }
            }
            .alert("Export finished", isPresented: Binding(get: { session.exportJob.finishedFile != nil },
                                                           set: { if !$0 { session.exportJob.finishedFile = nil } })) {
                Button("Show in Finder") {
                    if let url = session.exportJob.finishedFile { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    session.exportJob.finishedFile = nil
                }
                Button("OK", role: .cancel) { session.exportJob.finishedFile = nil }
            } message: {
                Text(session.exportJob.finishedFile?.lastPathComponent ?? "")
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
                Button("Leave It in the Folder", role: .cancel) { session.leaveUnplacedRecordings() }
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
            Divider()
            // Record and edit on the Mac; move it to the drive when it's done.
            Button("Move Project to Drive") { app.moveOpenProject(to: .drive) }
                .disabled(!app.hasRealProject || app.showingHome || app.openProjectPlace == .drive || app.moving != nil)
            Button("Move Project to Computer") { app.moveOpenProject(to: .computer) }
                .disabled(!app.hasRealProject || app.showingHome || app.openProjectPlace == .computer || app.moving != nil)
        }
    }
}

/// Menu-bar commands and their shortcuts (handoff §8). Single-key shortcuts that must not fire
/// while typing (S, J, K, L, Delete…) are handled by the transcript and timeline views instead.
struct EditorCommands: Commands {
    let session: EditorSession
    /// Read so the subtitle items follow Settings ▸ Languages you speak.
    @AppStorage(SpokenLanguages.key, store: .app) private var spokenCodes = ""
    private var subtitleLanguages: [Language] { SpokenLanguages.subtitleLanguages(SpokenLanguages.parse(spokenCodes) ?? SpokenLanguages.fromMac) }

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
            Button("Detect Languages Again") { session.detectLanguagesAgain() }
                .help("Checks again which of your languages each sentence is in (the EN / CS… tags), from the corrected text. Subtitles follow.")
            Divider()
            Button("Split at Playhead") { session.splitAtPlayhead() }
            Divider()
            // Captions (QUICK-004) and translated subtitles (CAP-005). C, like T and M, is
            // handled by the transcript and timeline views (EditorSession+Shortcuts.swift), so
            // typing a "c" in a text field never adds captions.
            Button("Add Captions to Selection (C)") { session.addCaptionsToSelection() }
                .disabled(!session.canAddCaptions)
            // One per language: the user's own and English (`SpokenLanguages`); ⌥⌘C is the first.
            ForEach(Array(subtitleLanguages.enumerated()), id: \.element) { i, language in
                Button("Add \(language.name) Subtitles to Selection") { session.addCaptionsToSelection(translateTo: language) }
                    .keyboardShortcut(i == 0 ? KeyboardShortcut("c", modifiers: [.command, .option]) : nil)
                    .disabled(!session.canAddCaptions)
            }
            Button("Caption Whole Video") { session.addCaptionsToWholeVideo() }
                .disabled(!session.hasWords)
            ForEach(subtitleLanguages, id: \.self) { language in
                Button("\(language.name) Subtitles for Whole Video") { session.addCaptionsToWholeVideo(translateTo: language) }
                    .disabled(!session.hasWords)
            }
            Divider()
            // Over the selected words, or at the playhead.
            Button("Add Title (T)") { session.addTitle() }
                .disabled(!session.canAddTitle)
            // Image search (OVL-007), at the playhead. (⌘I is Add Video….)
            Button("Insert Image…") { session.openImageSearch() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(session.packageURL == nil)
            // Stock video from Pixabay over the video, at the playhead.
            Button("Insert B-roll…") { session.openBrollSearch() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(session.packageURL == nil)
            // Free music and sound effects (Openverse), at the playhead.
            // AI animations for the whole video, suggested and checked first (ANIM-005).
            Button("Plan Animations…") { session.openAnimationPlan() }
                .disabled(session.packageURL == nil || !session.hasWords)
            Button("Insert Music…") { session.openAudioSearch(.music) }
                .disabled(session.packageURL == nil)
            Button("Insert Sound Effect…") { session.openAudioSearch(.soundEffect) }
                .disabled(session.packageURL == nil)
            Button("Copy Credits") { session.copyImageCredits() }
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
            // Speed changes: the selected words or stretch faster or slower.
            Menu("Selection Speed") {
                ForEach(EditorSession.speedChoices, id: \.speed) { choice in
                    Button(choice.name) { session.setSpeed(choice.speed) }
                }
                Divider()
                Button("Normal Speed") { session.setSpeed(nil) }
            }
            .disabled(session.selectedTimeRange == nil)
            Menu("Freeze Frame at Playhead") {
                ForEach(EditorSession.freezeChoices, id: \.self) { seconds in
                    Button("\(Int(seconds)) s") { session.insertFreeze(seconds: seconds) }
                }
            }
            .disabled(session.resolved.segments.isEmpty)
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
            // ⌘] / ⌘[ one step, with ⇧ all the way (QUICK-010).
            Button("Move Forward") { session.moveSelectedLayer(.forward) }
                .keyboardShortcut("]", modifiers: .command)
            Button("Move Back") { session.moveSelectedLayer(.backward) }
                .keyboardShortcut("[", modifiers: .command)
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
