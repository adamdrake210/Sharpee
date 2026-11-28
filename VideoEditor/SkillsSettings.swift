import SwiftUI
import EditorCore

/// Settings ▸ AI ▸ Editing skills (AI-001): the instructions the AI reads before a kind of edit,
/// e.g. "Shorts editing". Add, edit and delete them here; they're Markdown files, so they can
/// also be edited in any text editor (Show in Finder).
struct SkillsSettings: View {
    private let store = SkillStore.shared
    @State private var editing: SkillDraft?
    @State private var deleting: Skill?

    var body: some View {
        Section {
            if store.skills.isEmpty {
                Text("No skills yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(store.skills) { skill in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.name).font(.system(size: 13, weight: .medium))
                        Text(skill.useWhen.isEmpty ? "No \"use when\" yet" : "Use when \(skill.useWhen)")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button("Edit") { editing = SkillDraft(skill) }
                    Button { deleting = skill } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Move this skill to the Trash")
                }
            }
            HStack {
                Button { editing = SkillDraft(nil) } label: { Label("New Skill", systemImage: "plus") }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.open(SkillStore.folder) }
                Button("Reload") { store.reload() }
                    .help("Read the files again after editing them elsewhere")
            }
        } header: {
            Text("Editing skills")
        } footer: {
            Text("Write down how you like an edit done (\"Shorts: hook first, under 60 s…\"). The AI sees each skill's name and \"use when\", reads the right one before that kind of edit, and follows it. Refine them as you go.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { draft in SkillEditor(draft: draft) }
        .confirmationDialog("Move \"\(deleting?.name ?? "")\" to the Trash?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = deleting { store.delete(s) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        }
    }
}

/// A skill being edited (nil original: a new one).
struct SkillDraft: Identifiable {
    let id = UUID()
    let original: Skill?
    init(_ original: Skill?) { self.original = original }
}

/// The editor for one skill: name, when to use it, and the instructions.
struct SkillEditor: View {
    let draft: SkillDraft
    @State private var name = ""
    @State private var useWhen = ""
    @State private var text = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(draft.original == nil ? "New Skill" : "Edit Skill").font(.system(size: 15, weight: .semibold))
            TextField("Name, e.g. Shorts editing", text: $name)
            TextField("Use when…, e.g. making or editing a YouTube Short", text: $useWhen)
            Text("Instructions").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(minHeight: 320)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Text("Markdown works: headings, bullet lists.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 640)
        .onAppear {
            name = draft.original?.name ?? ""
            useWhen = draft.original?.useWhen ?? ""
            text = draft.original?.body ?? ""
        }
    }

    private func save() {
        let skill = Skill(name: name.trimmingCharacters(in: .whitespaces), useWhen: useWhen.trimmingCharacters(in: .whitespaces),
                          body: text.trimmingCharacters(in: .whitespacesAndNewlines))
        if skill.name != draft.original?.name, SkillStore.shared.skills.contains(where: { $0.name.lowercased() == skill.name.lowercased() }) {
            error = "There's already a skill called \"\(skill.name)\"."
            return
        }
        do {
            try SkillStore.shared.save(skill, replacing: draft.original?.name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
