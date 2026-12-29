import SwiftUI

/// Settings ▸ API Keys: every key the app uses, in one place. Each is kept in the login
/// Keychain (never in a project or the app's preferences) and can be pasted, replaced or removed.
struct APIKeysSettings: View {
    @AppStorage(AIProvider.settingKey, store: .app) private var provider = AIProvider.anthropic.rawValue
    /// Counts saves of the OpenAI key, so the model list is asked for again with the new key.
    @State private var openAIKeySaves = 0

    var body: some View {
        Form {
            Section {
                Picker("AI provider", selection: $provider) {
                    ForEach(AIProvider.allCases) { Text($0.name).tag($0.rawValue) }
                }
            } footer: {
                Text("Whose models do the AI work: the command bar (⌘K), New Short with AI, skills, markers, B-roll choices and subtitle translation. Uses your own key with that company. Without a key, those are off; everything else works.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if provider == AIProvider.openAI.rawValue {
                APIKeyRow(name: "OpenAI", placeholder: "sk-…",
                          usedFor: "Your OpenAI API key (an API key from the OpenAI platform, not a ChatGPT subscription).",
                          getKey: ("platform.openai.com", URL(string: "https://platform.openai.com/api-keys")!),
                          read: { APIKeyStore.key(for: .openAI) },
                          save: { APIKeyStore.save($0, for: .openAI); openAIKeySaves += 1 })
                    .id("openai")
                OpenAIModelPicker(keySaves: openAIKeySaves)
            } else {
                APIKeyRow(name: "Anthropic (Claude)", placeholder: "sk-ant-…",
                          usedFor: "Your Anthropic API key, for Claude.",
                          getKey: ("console.anthropic.com", URL(string: "https://console.anthropic.com/settings/keys")!),
                          read: { APIKeyStore.key(for: .anthropic) }, save: { APIKeyStore.save($0, for: .anthropic) })
                    .id("anthropic")
                ClaudeModelPicker()
                AnimationModelPicker()
            }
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

/// Which Claude model makes animations (`AssistantClient.animationModel`): animations gain
/// most from the strongest model, so it can differ from the main one.
private struct AnimationModelPicker: View {
    @AppStorage(AssistantClient.animationModelKey, store: .app) private var model = ""

    var body: some View {
        Section {
            Picker("Animation model", selection: $model) {
                Text("Same as above").tag("")
                ForEach(AssistantClient.Model.allCases) { Text($0.name).tag($0.rawValue) }
            }
        } footer: {
            Text("The model that writes animations. They gain most from the best model (Opus 5.6).")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// Which OpenAI model the AI features use (`OpenAIChat.model`): one of the models the user's
/// key can use, asked from OpenAI when the section appears (and on Refresh).
private struct OpenAIModelPicker: View {
    /// Changes when the key is saved or removed: the list is asked for again.
    let keySaves: Int
    @AppStorage(OpenAIChat.modelKey, store: .app) private var model = ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        Section {
            HStack {
                Picker("Model", selection: $model) {
                    if model.isEmpty { Text("Choose a model").tag("") }
                    // The saved choice stays listed even before the list arrives.
                    ForEach(models.contains(model) || model.isEmpty ? models : [model] + models, id: \.self) { Text($0).tag($0) }
                }
                .disabled(models.isEmpty && model.isEmpty)
                if loading { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await load() } }.disabled(loading)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                if let problem { Text(problem).foregroundStyle(.orange) }
                Text("The models your key can use, newest first. A model that reasons and calls tools well (a current GPT model) edits best. Costs aren't shown in the app for OpenAI models; see your usage on platform.openai.com.")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
        }
        .task(id: keySaves) { await load() }
    }

    private func load() async {
        guard let key = APIKeyStore.key(for: .openAI) else {
            models = []
            problem = "Save your OpenAI key above to see its models."
            return
        }
        loading = true
        defer { loading = false }
        do {
            models = try await OpenAIChat.fetchModels(apiKey: key)
            problem = models.isEmpty ? "No chat models were found for this key." : nil
        } catch {
            problem = "Couldn't list the models: \(error.localizedDescription)"
        }
    }
}
