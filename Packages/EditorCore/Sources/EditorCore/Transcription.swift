import Foundation

// Turning speech-recognition output into a `Transcript` (design doc §7).
//
// The recogniser (whisper.cpp) runs on the audio in chunks of about 25 seconds, cut at pauses.
// Each chunk gives a list of words with times relative to the chunk. Afterwards each sentence
// is tagged Czech or English from its text (`tagLanguages`), because Adam's videos mix both
// (brief §2). The code here is pure (no audio, no processes), so it's unit-tested.

/// One recognised chunk of a recording.
public struct RecognizedChunk: Sendable, Hashable {
    /// Where the chunk starts in the source, in seconds.
    public var offset: Double
    /// Language code the recogniser detected, e.g. "cs" or "en".
    public var languageCode: String
    /// Words with times relative to the chunk start.
    public var words: [RecognizedWord]

    public init(offset: Double, languageCode: String, words: [RecognizedWord]) {
        self.offset = offset; self.languageCode = languageCode; self.words = words
    }
}

public struct RecognizedWord: Sendable, Hashable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

public enum TranscriptAssembly {
    /// A pause at least this long after a sentence starts a new paragraph.
    public static let paragraphPause = 1.2
    /// A paragraph is also broken at the next sentence end once it's this long.
    public static let maxParagraphWords = 90

    /// Builds the words of a transcript from recognised chunks (in source order).
    public static func words(from chunks: [RecognizedChunk]) -> [Word] {
        var words: [Word] = []
        var wordsInParagraph = 0
        for chunk in chunks.sorted(by: { $0.offset < $1.offset }) {
            let language = Language(code: chunk.languageCode)
            for raw in chunk.words {
                let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !isNonSpeech(text) else { continue }
                // Punctuation on its own (",", ".") belongs to the previous word.
                if text.allSatisfy({ $0.isPunctuation }), let last = words.indices.last {
                    words[last].text += text
                    words[last].originalText += text
                    words[last].sentenceEnd = endsSentence(words[last].text)
                    continue
                }
                var start = chunk.offset + raw.start
                var end = chunk.offset + max(raw.end, raw.start)
                // Keep words in order and non-overlapping (recogniser times can wobble).
                if let previous = words.last {
                    start = max(start, previous.range.end)
                    end = max(end, start)
                }
                var word = Word(text: text, range: TimeRange(start, end), language: language)
                word.sentenceEnd = endsSentence(text)
                if let previous = words.last {
                    let pause = start - previous.range.end
                    let longParagraph = wordsInParagraph >= maxParagraphWords
                    word.paragraphStart = previous.sentenceEnd && (pause >= paragraphPause || longParagraph)
                } else {
                    word.paragraphStart = true
                }
                wordsInParagraph = word.paragraphStart ? 1 : wordsInParagraph + 1
                words.append(word)
            }
        }
        return words
    }

    /// Sets each sentence's language from its text. `detect` returns the language of a
    /// sentence, or nil when it can't tell (e.g. "OK."); those keep the previous sentence's.
    public static func tagLanguages(_ words: inout [Word], fallback: Language = .cs,
                                    detect: (String) -> Language?) {
        var current = fallback
        var start = 0
        while start < words.count {
            var end = start
            while end < words.count - 1 && !words[end].sentenceEnd { end += 1 }
            let sentence = words[start...end].map(\.text).joined(separator: " ")
            if let language = detect(sentence) { current = language }
            for i in start...end { words[i].language = current }
            start = end + 1
        }
    }

    /// "Hello." / "right?" / "věc!" / "konec…" / "end.\"" end a sentence.
    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)»"))
        guard let last = trimmed.last else { return false }
        return ".?!…".contains(last)
    }

    /// Markers the recogniser emits for silence or noise: "[BLANK_AUDIO]", "(music)", "[ Pause ]".
    static func isNonSpeech(_ text: String) -> Bool {
        (text.hasPrefix("[") && text.hasSuffix("]")) || (text.hasPrefix("(") && text.hasSuffix(")"))
            || (text.hasPrefix("*") && text.hasSuffix("*") && text.count > 1)
    }
}

extension Language {
    /// Maps a recogniser language code to the languages the app knows. Anything that isn't
    /// Czech is treated as English for now (Slovak, often confused with Czech, counts as Czech).
    public init(code: String) {
        switch code.lowercased() {
        case "cs", "sk": self = .cs
        default: self = .en
        }
    }
}

extension Project {
    /// Sets (or replaces) the transcript of a recording.
    ///
    /// When a recording is transcribed again, the new words get new IDs. So that nothing is
    /// lost: items anchored to an old word move to the new word at the same time (keeping the
    /// exact time via the offset), and corrected words keep their correction when the new
    /// transcript heard the same thing there.
    public mutating func setTranscript(_ transcript: Transcript) {
        guard let i = transcripts.firstIndex(where: { $0.source == transcript.source }) else {
            transcripts.append(transcript)
            return
        }
        let old = transcripts[i].words
        var new = transcript.words

        // Keep corrections.
        for o in old where o.text != o.originalText {
            if let n = new.firstIndex(where: {
                $0.range.overlaps(o.range) && $0.originalText.lowercased() == o.originalText.lowercased()
            }) {
                new[n].text = o.text
            }
        }

        // Re-anchor items.
        let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        func moved(_ anchor: Anchor) -> Anchor {
            guard case .word(let id, let edge, let offset) = anchor, let o = oldByID[id],
                  !new.isEmpty else { return anchor }
            let t = edge == .start ? o.range.start : o.range.end
            func edgeTime(_ w: Word) -> Double { edge == .start ? w.range.start : w.range.end }
            let nearest = new.min { abs(edgeTime($0) - t) < abs(edgeTime($1) - t) }!
            return .word(nearest.id, edge: edge, offset: offset + t - edgeTime(nearest))
        }
        for v in videos.indices {
            for l in videos[v].layers.indices {
                for k in videos[v].layers[l].items.indices {
                    videos[v].layers[l].items[k].start = moved(videos[v].layers[l].items[k].start)
                    videos[v].layers[l].items[k].end = moved(videos[v].layers[l].items[k].end)
                }
            }
        }
        transcripts[i] = Transcript(source: transcript.source, words: new)
    }
}
