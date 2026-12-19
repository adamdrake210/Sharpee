import SwiftUI

/// Settings ▸ API Keys: every key the app uses, in one place. Each is kept in the login
/// Keychain (never in a project or the app's preferences) and can be pasted, replaced or removed.
struct APIKeysSettings: View {
    var body: some View {
        Form {
            APIKeyRow(name: "Anthropic (Claude)", placeholder: "sk-ant-…",
                      usedFor: "Used by the command bar (⌘K), New Short with AI, B-roll choices and subtitle translation (Claude, through your Anthropic account). Without it, those are off; everything else works.",
                      getKey: ("console.anthropic.com", URL(string: "https://console.anthropic.com/settings/keys")!),
                      read: { APIKeyStore.key }, save: APIKeyStore.save)
            ClaudeModelPicker()
            APIKeyRow(name: "Pixabay (B-roll)", placeholder: "Pixabay API key",
                      usedFor: "Used by Insert B-roll… (⇧⌘B) to search free stock video. Your key is shown on Pixabay's API page once you're logged in.",
                      getKey: ("pixabay.com/api/docs", URL(string: "https://pixabay.com/api/docs/")!),
                      read: { BrollSearch.key }, save: BrollSearch.saveKey)
            APIKeyRow(name: "Coverr (B-roll)", placeholder: "Coverr API key",
                      usedFor: "A second source of free stock video for Insert B-roll… and the AI's B-roll, searched together with Pixabay. Videos by Coverr (coverr.co). Sign in there, then Profile ▸ API ▸ create an application.",
                      getKey: ("coverr.co/developers", URL(string: "https://coverr.co/developers")!),
                      read: { CoverrSearch.key }, save: CoverrSearch.saveKey)
            Section {
                Text("Image search (⇧⌘I) uses Openverse, which needs no key.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// One key: whether it's saved (with its last four characters, to tell keys apart), a box to
/// paste a new one, and Remove.
private struct APIKeyRow: View {
    let name: String
    let placeholder: String
    let usedFor: String
    /// Where to get a key: the link's text and address.
    let getKey: (String, URL)
    let read: () -> String?
    let save: (String) -> Void

    @State private var draft = ""
    /// The saved key's last four characters, or nil if there's none. Read when the row appears
    /// (reading the Keychain can ask for permission, so not before the tab is opened).
    @State private var savedEnding: String?

    var body: some View {
        Section {
            SecureField("Key", text: $draft, prompt: Text(savedEnding == nil ? placeholder : "Paste a new key to replace it"))
                .onSubmit(store)
            HStack {
                Text(savedEnding.map { "A key is saved (ending …\($0))." } ?? "No key yet.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if savedEnding != nil { Button("Remove") { save(""); refresh() } }
                Button("Save", action: store).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text(name)
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                Text(usedFor).foregroundStyle(.secondary)
                Link("Get a key at \(getKey.0)", destination: getKey.1)
            }
            .font(.system(size: 11))
        }
        .onAppear(perform: refresh)
    }

    private func store() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        save(draft)
        draft = ""
        refresh()
    }

    private func refresh() { savedEnding = read().map { String($0.suffix(4)) } }
}

/// Which Claude model the AI features use (`AssistantClient.chosen`). Opus is the most
/// capable; Sonnet and Haiku cost less.
private struct ClaudeModelPicker: View {
    @AppStorage(AssistantClient.modelKey, store: .app) private var model = AssistantClient.Model.opus.rawValue

    var body: some View {
        Section {
            Picker("Model", selection: $model) {
                ForEach(AssistantClient.Model.allCases) { Text($0.name).tag($0.rawValue) }
            }
        } footer: {
            Text("The Claude model for every AI feature. Costs shown in the app follow it.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
