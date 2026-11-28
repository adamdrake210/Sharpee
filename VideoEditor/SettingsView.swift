import AppKit
import SwiftUI
import EditorCore

/// The Settings window (⌘,), in two tabs. General: the media library folder (LIB-003), the
/// vocabulary, default zoom and export loudness. AI: the Anthropic API key (kept in the Keychain,
/// not in the project or the app's preferences), the editing skills and the agent API.
struct SettingsView: View {
    @State private var key = ""
    @State private var saved = APIKeyStore.key != nil
    @State private var libraryPath = (MediaLibrary.folder.path as NSString).abbreviatingWithTildeInPath
    @State private var zoom = EditorSession.defaultZoom
    @State private var loudness = EditorSession.loudnessTarget

    /// The open tab (remembered; `-SettingsTab ai` opens the AI tab, for testing).
    @AppStorage("SettingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            Form {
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
                VocabularyEditor()
            } header: {
                Text("Vocabulary")
            } footer: {
                Text("Names, Czech words and terms to spell right, for every project. Each new transcription gets them as a hint, and the \"misheard as\" spellings are fixed automatically. For transcripts made earlier: Edit Video ▸ Apply Vocabulary Fixes. Tip: correct a word in the transcript, then right-click it ▸ Add to Vocabulary.")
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
                EndCardSettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag("general")

            // AI: the Anthropic key, the editing skills the AI follows (AI-001) and the agent API.
            Form {
            Section {
                SecureField("Anthropic API key", text: $key, prompt: Text(saved ? "Saved in the Keychain" : "sk-ant-…"))
                    .onSubmit(save)
                HStack {
                    Text(saved ? "A key is saved." : "No key yet.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if saved { Button("Remove") { APIKeyStore.save(""); saved = APIKeyStore.key != nil } }
                    Button("Save", action: save).disabled(key.isEmpty)
                }
            } header: {
                Text("Claude")
            } footer: {
                Text("Used by the command bar (⌘K), New Short with AI and subtitle translation (Claude, \(Translator.model), through your Anthropic account). Get a key at console.anthropic.com.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
                SkillsSettings()
                AgentAPISettings()
            }
            .formStyle(.grouped)
            .tabItem { Label("AI", systemImage: "sparkles") }
            .tag("ai")
        }
        .frame(width: 620, height: 640)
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

    private func save() {
        APIKeyStore.save(key)
        key = ""
        saved = APIKeyStore.key != nil
    }
}
