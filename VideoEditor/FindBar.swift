import SwiftUI
import EditorCore

/// Find & replace across the transcript (TXT-009), under the transcript header. It shows how
/// many matches there are before anything changes; Replace All corrects the text only (never
/// cuts) as one undoable edit, in every recording of the project.
struct FindBar: View {
    let session: EditorSession
    @State private var matchCase = false
    @State private var wholeWords = true
    /// Which match the arrows last went to.
    @State private var current = -1
    @State private var result: String?
    @FocusState private var findFocused: Bool

    private var query: String { session.findQuery }
    private var replacement: String { session.findReplacement }
    private var search: FindReplace { FindReplace(query: query, matchCase: matchCase, wholeWords: wholeWords) }
    private var matches: [FindReplace.Match] { search.matches(in: session.project) }
    /// Matches that are in the video (not in cut parts), which the arrows can go to.
    /// (Given the matches, so the whole project isn't searched twice per keystroke.)
    private func visible(_ matches: [FindReplace.Match]) -> [FindReplace.Match] {
        let kept = session.resolved.wordTimes
        return matches.filter { $0.words.allSatisfy { kept[$0] != nil } }
    }

    var body: some View {
        let all = matches, shown = visible(all)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                field("Find", text: Binding(get: { session.findQuery }, set: { session.findQuery = $0 })).focused($findFocused).onSubmit { step(1) }
                Text(countText(all.count, shown.count))
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .frame(minWidth: 70, alignment: .leading)
                Button { step(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled(shown.isEmpty).help("Previous match")
                Button { step(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(shown.isEmpty).help("Next match (Return)")
                Button { session.findBarShown = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction).help("Close (Esc)")
            }
            HStack(spacing: 6) {
                field("Replace with", text: Binding(get: { session.findReplacement }, set: { session.findReplacement = $0 })).onSubmit(replaceAll)
                Button("Replace All", action: replaceAll)
                    .disabled(all.isEmpty || replacement.trimmingCharacters(in: .whitespaces).isEmpty
                              || search.replacementTooShort(replacement))
            }
            HStack(spacing: 12) {
                Toggle("Match case", isOn: $matchCase)
                Toggle("Whole words", isOn: $wholeWords)
                Spacer()
            }
            .toggleStyle(.checkbox).font(.system(size: 11))
            if search.replacementTooShort(replacement) {
                note("Use at least as many words as you're searching for: a word can't be removed by replacing it. Cut it instead.")
            } else if let result {
                Text(result).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color(Theme.windowBackground))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
        .onAppear { findFocused = true }
        .onChange(of: session.findQuery) { current = -1; result = nil }
        .onChange(of: matchCase) { current = -1 }
        .onChange(of: wholeWords) { current = -1 }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.roundedBorder).font(.system(size: 12))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func countText(_ all: Int, _ shown: Int) -> String {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        if all == 0 { return "No matches" }
        let base = "\(current >= 0 ? "\(current + 1) of " : "")\(shown) match\(shown == 1 ? "" : "es")"
        return all > shown ? base + " (+\(all - shown) in cut parts)" : base
    }

    /// Selects the next (or previous) match in the transcript and moves the playhead there.
    private func step(_ by: Int) {
        let list = visible(matches)
        guard !list.isEmpty else { return }
        current = (current + by + list.count) % list.count
        let m = list[current]
        guard let first = m.words.first, let last = m.words.last else { return }
        if let t = session.resolved.wordTimes[first]?.start { session.seek(to: t) }
        session.selection = .words(from: first, through: last)
    }

    private func replaceAll() {
        let ops = search.corrections(in: session.project, replacement: replacement)
        guard !ops.isEmpty else { return }
        let n = matches.count
        let q = query.trimmingCharacters(in: .whitespaces), r = replacement.trimmingCharacters(in: .whitespaces)
        session.perform(ops, label: "Replace “\(q)” with “\(r)”")
        result = "Replaced \(n) match\(n == 1 ? "" : "es"). Undo (⌘Z) puts them back."
        current = -1
    }
}
