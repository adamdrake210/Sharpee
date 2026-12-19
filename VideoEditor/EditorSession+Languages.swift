import Foundation
import EditorCore

/// Czech or English per stretch of the transcript (the CS / EN tags), which decides which way
/// subtitles translate. Set by the transcriber from each sentence's text; these keep it right
/// afterwards: a correction re-checks its sentence, a click on a tag switches its stretch, and
/// Detect Languages Again re-checks everything from the corrected text.
extension EditorSession {
    /// Where a word is: which transcript, and its index there.
    private func locate(_ word: WordID) -> (transcript: Int, index: Int)? {
        for (t, transcript) in project.transcripts.enumerated() {
            if let i = transcript.words.firstIndex(where: { $0.id == word }) { return (t, i) }
        }
        return nil
    }

    /// The sentence containing word `i` of `words` (from after the previous sentence end to the
    /// next one).
    static func sentence(around i: Int, in words: [Word]) -> ClosedRange<Int> {
        var a = i, b = i
        while a > 0, !words[a - 1].sentenceEnd { a -= 1 }
        while b < words.count - 1, !words[b].sentenceEnd { b += 1 }
        return a...b
    }

    /// Ops that make `new`'s languages true of the transcript's words (`old`): one
    /// `setLanguage` per run of changed words with the same new language.
    static func languageOps(old: [Word], new: [Word]) -> [EditOperation] {
        var ops: [EditOperation] = []
        var i = 0
        while i < old.count {
            guard old[i].language != new[i].language else { i += 1; continue }
            var j = i
            while j + 1 < old.count, old[j + 1].language != new[j + 1].language, new[j + 1].language == new[i].language { j += 1 }
            ops.append(.setLanguage(from: old[i].id, through: old[j].id, new[i].language))
            i = j + 1
        }
        return ops
    }

    /// A correction changes the sentence's text, so its language is checked again (e.g.
    /// "Hej Čači PT, can you speak…" looked Czech; corrected to "Hey Chat GPT…" it's English).
    /// Returns the ops to apply with the correction, in the same undo step.
    func languageOps(correcting word: WordID, to text: String) -> [EditOperation] {
        guard let (t, i) = locate(word) else { return [] }
        var words = project.transcripts[t].words
        words[i].text = text
        let sentence = Self.sentence(around: i, in: words)
        guard let language = Transcriber.sentenceLanguage(words[sentence].map(\.text).joined(separator: " ")) else { return [] }
        var new = words
        for k in sentence { new[k].language = language }
        return Self.languageOps(old: project.transcripts[t].words, new: new)
    }

    /// A click on a language tag (EN, CS…): the words it labels switch to the user's next
    /// language (`SpokenLanguages`). (The transcript view passes the words between this tag
    /// and the next.)
    func switchLanguage(of words: [WordID], from language: Language, spoken: [Language] = SpokenLanguages.current) {
        let other = SpokenLanguages.next(after: language, in: spoken)
        guard other != language else { return }
        // One op per recording, from its first to its last word here.
        var spans: [Int: ClosedRange<Int>] = [:]
        for id in words {
            guard let (t, i) = locate(id) else { continue }
            spans[t] = spans[t].map { min($0.lowerBound, i)...max($0.upperBound, i) } ?? i...i
        }
        let ops: [EditOperation] = spans.sorted { $0.key < $1.key }.map { t, span in
            let w = project.transcripts[t].words
            return .setLanguage(from: w[span.lowerBound].id, through: w[span.upperBound].id, other)
        }
        guard !ops.isEmpty else { return }
        perform(ops, label: "Mark as \(other.name)")
    }

    /// Transcript ▸ Detect Languages Again: every sentence of the recordings in this project is
    /// checked again from its text as it is now (with corrections), in one undo step. Returns
    /// how many words changed language.
    @discardableResult
    func detectLanguagesAgain() -> Int {
        var ops: [EditOperation] = []
        var changed = 0
        for transcript in project.transcripts where !transcript.words.isEmpty {
            var new = transcript.words
            TranscriptAssembly.tagLanguages(&new, fallback: new[0].language) { Transcriber.sentenceLanguage($0) }
            changed += zip(transcript.words, new).filter { $0.language != $1.language }.count
            ops += Self.languageOps(old: transcript.words, new: new)
        }
        if !ops.isEmpty { perform(ops, label: "Detect languages again") }
        return changed
    }
}
