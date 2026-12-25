import SwiftUI
import EditorCore

/// The command bar (⌘K, QUICK-008): type an instruction, Return, and Claude carries it out
/// in the open project with the agent tools (`AssistantRun`). Shows what it's doing, then
/// its answer, what it cost, and Undo for the whole run (one undo step, AI-009).
struct CommandBar: View {
    let session: EditorSession
    @State private var text = ""
    @FocusState private var focused: Bool

    private var run: AssistantRun { session.assistant }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(Color(Theme.accent))
                TextField("Ask the AI to edit… e.g. \"put logo512 in the bottom right of the whole video\"", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    // Starts three lines tall and grows with the text up to 15 lines (then scrolls),
                    // so a long instruction can be read in full. Return sends; ⌥Return adds a line.
                    .lineLimit(3...15)
                    .focused($focused)
                    .onSubmit(send)
                    .disabled(run.isRunning)
                if run.isRunning {
                    Button("Stop") { run.cancel() }.controlSize(.small)
                }
            }
            if !run.isRunning && text.contains(where: { !$0.isWhitespace }) {
                Text("Return sends · ⌥Return for a new line")
                    .font(.system(size: 10)).foregroundStyle(Color(Theme.secondaryLabel))
            }

            if run.isRunning || run.reply != nil || run.error != nil || !run.steps.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(run.steps.enumerated()), id: \.offset) { _, step in
                        Label(step, systemImage: "checkmark.circle")
                            .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    }
                    if let status = run.status {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(status).font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                        }
                    }
                    if let reply = run.reply, !run.isRunning {
                        Text(reply).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if let error = run.error {
                        Text(error).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !run.isRunning, run.cost > 0 || didEdit {
                    HStack {
                        if run.cost > 0 {
                            Text(String(format: "Cost about $%.3f", run.cost))
                                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                        }
                        Spacer()
                        if didEdit {
                            Button("Undo") { session.undo() }
                                .controlSize(.small)
                                .help("Undo everything this instruction changed")
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 580)
        .onAppear { focused = true }
    }

    /// The last change in History is this run's (so Undo reverts exactly it).
    private var didEdit: Bool {
        guard let id = run.runID, let last = session.editor.history.last else { return false }
        return last.runID == id
    }

    private func send() {
        let instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !run.isRunning else { return }
        run.start(instruction, session: session)
        text = ""
    }
}
