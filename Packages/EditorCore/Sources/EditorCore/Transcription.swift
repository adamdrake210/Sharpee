import Foundation

// Turning speech-recognition output into a `Transcript` (design doc §7).
//
// The recogniser (whisper.cpp) runs on the audio in chunks of about 25 seconds, cut at pauses,
// so the language can be detected separately for each chunk: Adam's videos mix Czech and
// English (brief §2). Each chunk gives a list of words with times relative to the chunk.
// The code here is pure (no audio, no processes), so it's unit-tested.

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
    public mutating func setTranscript(_ transcript: Transcript) {
        if let i = transcripts.firstIndex(where: { $0.source == transcript.source }) {
            transcripts[i] = transcript
        } else {
            transcripts.append(transcript)
        }
    }
}
