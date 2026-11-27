import SwiftUI

/// The Settings window (⌘,). For now: the Anthropic API key used to translate subtitles
/// (CAP-007). The key is kept in the Keychain, not in the project or the app's preferences.
struct SettingsView: View {
    @State private var key = ""
    @State private var saved = APIKeyStore.key != nil

    var body: some View {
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

    private func save() {
        APIKeyStore.save(key)
        key = ""
        saved = APIKeyStore.key != nil
    }
}
