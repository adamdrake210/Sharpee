import SwiftUI
import EditorCore

/// Update Skill from My Changes… (toolbar ▸ project name, AI-006): lists what the user changed
/// since the AI's "Edit Whole Video with AI" run, asks Claude to rewrite the skill from it, and
/// shows the new skill to check (and edit) before saving.
struct SkillFeedbackSheet: View {
    @Bindable var session: EditorSession
    @Environment(\.dismiss) private var dismiss

    @State private var loaded = false
    @State private var edit: SkillFeedback.AIEdit?
    @State private var changes: [String] = []
    @State private var skillName = ""
    @State private var note = ""
    @State private var asking = false
    @State private var error: String?
    @State private var answer: SkillUpdater.Answer?
    @State private var newBody = ""

    private var hasKey: Bool { AssistantClient.testURL != nil || APIKeyStore.key != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update Skill from My Changes").font(.system(size: 15, weight: .semibold))
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else if let edit {
                if let answer { result(answer) } else { request(edit) }
            } else {
                Text("This video wasn't made with Edit Whole Video with AI, so there's no AI edit to compare with. Open the AI's copy (named \"\(session.video.name) · skill name\") and try again.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("OK") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(18)
        .frame(width: 640)
        .task {
            // Reading the log and comparing takes a moment on a long video: after the sheet shows.
            if let found = session.skillFeedback() {
                edit = found.edit
                changes = found.changes
            }
            let skills = SkillStore.shared
            skillName = edit?.skill.flatMap { skills.skill(named: $0)?.name } ?? skills.skills.first?.name ?? ""
            loaded = true
            #if DEBUG
            if UserDefaults.app.string(forKey: "testUpdateSkill") == "ask", edit != nil { ask() }   // LaunchOptions
            #endif
        }
    }

    // MARK: - Step 1: the changes, and asking Claude

    @ViewBuilder private func request(_ edit: SkillFeedback.AIEdit) -> some View {
        Text("The AI edited this video \(edit.date.formatted(date: .abbreviated, time: .shortened)). Since then you've made these changes. The AI looks for patterns in them and rewrites the skill, so next time's edit needs fewer fixes.")
            .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
            .fixedSize(horizontal: false, vertical: true)
        if changes.isEmpty {
            Text("You haven't changed anything since the AI's edit. Fix the video first (restore cuts, delete B-roll…), or just tell the AI below what to change.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                        Text("• " + line).font(.system(size: 12)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 260)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
        }
        Picker("Skill to update", selection: $skillName) {
            ForEach(SkillStore.shared.skills, id: \.name) { Text($0.name).tag($0.name) }
        }
        TextField("Anything else the AI should know? (optional, e.g. ums are fine in a monologue)", text: $note, axis: .vertical)
            .lineLimit(2...4)
        if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
        HStack {
            if asking { ProgressView().controlSize(.small); Text("Asking the AI…").font(.system(size: 12)) }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
            Button("Ask the AI to Update the Skill") { ask() }
                .keyboardShortcut(.defaultAction)
                .disabled(asking || !hasKey || SkillStore.shared.skill(named: skillName) == nil
                          || (changes.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        if !hasKey {
            Text("Add your \(AIProvider.chosen.name) API key in Settings (⌘,) ▸ API Keys first.").font(.system(size: 11)).foregroundStyle(.orange)
        }
    }

    private func ask() {
        guard let skill = SkillStore.shared.skill(named: skillName),
              let key = AssistantClient.testURL != nil ? "test" : APIKeyStore.key else { return }
        asking = true
        error = nil
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let reply = try await SkillUpdater.ask(skill: skill, changes: changes, note: note, apiKey: key)
                answer = reply
                newBody = reply.body
            } catch {
                self.error = error.localizedDescription
            }
            asking = false
        }
    }

    // MARK: - Step 2: Claude's new skill, to check and save

    @ViewBuilder private func result(_ answer: SkillUpdater.Answer) -> some View {
        Text("What the AI changed in \"\(skillName)\":").font(.system(size: 12, weight: .semibold))
        ScrollView {
            Text(answer.summary).font(.system(size: 12)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .frame(maxHeight: 140)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
        Text("The new skill (you can change it before saving):").font(.system(size: 12, weight: .semibold))
        TextEditor(text: $newBody)
            .font(.system(size: 12))
            .frame(height: 280)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
        if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
        HStack {
            // (No cost with OpenAI: its prices aren't known to the app.)
            if answer.cost > 0 {
                Text(String(format: "Cost about $%.3f", answer.cost)).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
            Spacer()
            Button("Back") { self.answer = nil }
            Button("Cancel", role: .cancel) { dismiss() }
            Button("Save Skill") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(newBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func save() {
        guard var skill = SkillStore.shared.skill(named: skillName) else { return }
        skill.body = newBody.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try SkillStore.shared.save(skill)
            dismiss()
            session.notice = ("Skill updated", "\"\(skill.name)\" is saved. The next Edit Whole Video with AI follows the new version (Settings ▸ AI shows it).")
        } catch {
            self.error = "Couldn't save the skill: \(error.localizedDescription)"
        }
    }
}
