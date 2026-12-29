import AppKit
import SwiftUI
import EditorCore

/// The Settings window (⌘,), in three tabs. General: the media library folder (LIB-003), the
/// vocabulary, default zoom and export loudness. AI: the editing skills and the agent API.
/// API Keys: the Anthropic and Pixabay keys (kept in the Keychain).
struct SettingsView: View {
    @State private var libraryPath = (MediaLibrary.folder.path as NSString).abbreviatingWithTildeInPath
    @State private var drivePath = UserDefaults.app.string(forKey: ProjectPlaces.driveFolderKey) ?? ""
    @State private var zoom = EditorSession.defaultZoom
    @State private var loudness = EditorSession.loudnessTarget

    /// The open tab (remembered; `-SettingsTab ai` or `keys` opens that tab, for testing).
    @AppStorage("SettingsTab", store: .app) private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            Form {
            Section {
                LabeledContent("On this Mac") {
                    Text((ProjectPlaces.computerFolder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Text("On the drive")
                    Spacer()
                    Text(drivePath.isEmpty ? "None" : drivePath).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(drivePath.isEmpty ? .secondary : .primary)
                    Button("Choose…", action: chooseDriveFolder)
                    if !drivePath.isEmpty {
                        Button("Clear") {
                            UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey)
                            drivePath = ""
                        }
                    }
                }
            } header: {
                Text("Projects")
            } footer: {
                Text("New projects and recordings go on this Mac. On the home screen, right-click a project ▸ Move to Drive when you've finished editing it (or File ▸ Move Project to Drive), and Move to Computer to work on it again.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Text(libraryPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(MediaLibrary.folder) }
                    Button("Choose…", action: chooseLibrary)
                }
            } header: {
                Text("Media library")
            } footer: {
                Text("Intros, overlays, photos, sounds and music you reuse across videos. Everything in this folder shows in the sidebar; add files there in Finder or with + in the sidebar.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                SpokenLanguagesEditor()
            } header: {
                Text("Languages you speak")
            } footer: {
                Text("What your videos are spoken in. Transcription listens for these; with two, each sentence is tagged with its language (EN, CS…), and a click on a tag switches it. Subtitles offer them first. Changing them affects new transcriptions (or Edit Video ▸ Transcribe Again).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                VocabularyEditor()
            } header: {
                Text("Vocabulary")
            } footer: {
                Text("Names, foreign words and terms to spell right, for every project. Each new transcription gets them as a hint, and the \"misheard as\" spellings are fixed automatically. For transcripts made earlier: Edit Video ▸ Apply Vocabulary Fixes. Tip: correct a word in the transcript, then right-click it ▸ Add to Vocabulary.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                Stepper(value: Binding(get: { zoom.amount }, set: { zoom.amount = ($0 * 100).rounded() / 100; EditorSession.defaultZoom = zoom }),
                        in: Zoom.amounts, step: 0.01) {
                    Text("Amount: \(Int((zoom.amount * 100).rounded()))%")
                }
                Stepper(value: Binding(get: { zoom.easeSeconds }, set: { zoom.easeSeconds = ($0 * 10).rounded() / 10; EditorSession.defaultZoom = zoom }),
                        in: Zoom.eases, step: 0.1) {
                    Text(zoom.easeSeconds == 0 ? "Ease in: none (punch-in)" : String(format: "Ease in: %.1f s", zoom.easeSeconds))
                }
            } header: {
                Text("Default zoom")
            } footer: {
                Text("What Z and the first item of the timeline's right-click Zoom menu give a scene.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                Stepper(value: Binding(get: { EditorSession.loudnessTarget },
                                       set: { EditorSession.loudnessTarget = $0; loudness = $0 }),
                        in: -24 ... -9, step: 1) {
                    Text("Target: \(LoudnessMeter.format(loudness))")
                }
            } header: {
                Text("Export loudness")
            } footer: {
                Text("\"Make YouTube-ready\" brings the export to this loudness. YouTube plays videos at about −14 LUFS; podcasts often use −16.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
                ShortsPacingSettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag("general")

            // AI: the editing skills the AI follows (AI-001) and the agent API.
            Form {
                SkillsSettings()
                AnimationStylesSettings()
                AgentAPISettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("AI", systemImage: "sparkles") }
            .tag("ai")

            APIKeysSettings()
                .tabItem { Label("API Keys", systemImage: "key") }
                .tag("keys")
        }
        .frame(width: 620, height: 640)
    }

    private func chooseDriveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = ProjectPlaces.driveFolder ?? URL(fileURLWithPath: "/Volumes")
        panel.message = "Choose (or make) the folder on your external drive that finished projects move to."
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.app.set(url.path, forKey: ProjectPlaces.driveFolderKey)
        drivePath = url.path
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = MediaLibrary.folder
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        MediaLibrary.setFolder(url)
        libraryPath = (url.path as NSString).abbreviatingWithTildeInPath
    }
}
