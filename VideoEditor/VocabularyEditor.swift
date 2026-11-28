import SwiftUI
import EditorCore

/// Settings ▸ Vocabulary (TXT-010): terms to spell right, each with what it's often misheard
/// as (comma-separated). Saved as you type; used by every new transcription.
struct VocabularyEditor: View {
    @State private var vocabulary = VocabularyStore.vocabulary
    @State private var newTerm = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if vocabulary.entries.isEmpty {
                Text("No words yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Word or name").frame(width: 150, alignment: .leading)
                    Text("Often misheard as (comma-separated)")
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach($vocabulary.entries) { $entry in
                HStack(spacing: 6) {
                    TextField("", text: $entry.term).frame(width: 150)
                    TextField("e.g. check, chek", text: Binding(
                        get: { entry.misheardAs.joined(separator: ", ") },
                        set: { entry.misheardAs = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                    Button {
                        vocabulary.entries.removeAll { $0.id == entry.id }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove")
                }
            }
            HStack(spacing: 6) {
                TextField("Add a word or name…", text: $newTerm).frame(width: 150).onSubmit(add)
                Button("Add", action: add).disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 12))
        .onChange(of: vocabulary) { VocabularyStore.vocabulary = vocabulary }
    }

    private func add() {
        vocabulary.add(newTerm)
        newTerm = ""
    }
}
