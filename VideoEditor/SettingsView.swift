import AppKit
import SwiftUI

/// The Settings window (⌘,): the media library folder (LIB-003) and the Anthropic API key
/// used to translate subtitles (CAP-007). The key is kept in the Keychain, not in the project or the app's preferences.
struct SettingsView: View {
    @State private var key = ""
    @State private var saved = APIKeyStore.key != nil
    @State private var libraryPath = (MediaLibrary.folder.path as NSString).abbreviatingWithTildeInPath

    var body: some View {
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
                Text("Translation")
            } footer: {
                Text("Subtitles are translated by Claude (\(Translator.model)) through your Anthropic account. Only the sentences being translated are sent. Get a key at console.anthropic.com.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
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
