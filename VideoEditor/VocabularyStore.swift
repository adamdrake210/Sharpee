import Foundation
import EditorCore

/// The custom vocabulary (TXT-010), shared by every project: kept in the app's preferences
/// as JSON. Edited in Settings, or added from the transcript (right-click ▸ Add to Vocabulary).
@MainActor
enum VocabularyStore {
    private static let key = "Vocabulary"

    static var vocabulary: Vocabulary {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return Vocabulary() }
            return (try? JSONDecoder().decode(Vocabulary.self, from: data)) ?? Vocabulary()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

extension EditorSession {
    /// Right-click ▸ Add to Vocabulary: the selected words as they're written now. If they've
    /// been corrected, what was heard is saved as a mishearing, fixed in future transcripts.
    func addSelectionToVocabulary() {
        guard let (a, b) = selectedWordRange, let i = resolved.keptWords.firstIndex(of: a),
              let j = resolved.keptWords.firstIndex(of: b) else { return }
        let words = resolved.keptWords[i...j].compactMap { project.word($0)?.word }
        let clean = { (s: String) in String(FindReplace.split(s).core) }
        let term = words.map(\.text).joined(separator: " ")
        let heard = words.map(\.originalText).joined(separator: " ")
        var v = VocabularyStore.vocabulary
        v.add(clean(term), misheardAs: [clean(heard)])
        VocabularyStore.vocabulary = v
    }

    /// Edit Video ▸ Apply Vocabulary Fixes: the vocabulary's "misheard as" fixes on this
    /// project's transcripts (made before those fixes were added), as one undoable edit.
    func applyVocabularyFixes() {
        let ops = VocabularyStore.vocabulary.corrections(in: project)
        guard !ops.isEmpty else { lastError = "Nothing to fix: no word in the transcript matches a \"misheard as\" entry."; return }
        perform(ops, label: "Apply vocabulary fixes")
    }
}
