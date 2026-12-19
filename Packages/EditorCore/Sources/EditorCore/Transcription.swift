import Foundation

// Turning speech-recognition output into a `Transcript` (design doc §7).
//
// The recogniser (whisper.cpp) runs on the audio in chunks of about 25 seconds, cut at pauses.
// Each chunk gives a list of words with times relative to the chunk. Afterwards each sentence
// is tagged with its language from its text (`tagLanguages`), because a video can mix two
// (brief §2). The code here is pure (no audio, no processes), so it's unit-tested.

/// One recognised chunk of a recording.
public struct RecognizedChunk: Sendable, Hashable {
    /// Where the chunk starts in the source, in seconds.
    public var offset: Double
    /// Language code the recogniser detected, e.g. "en" or "cs".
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
    /// When the word starts according to whisper's DTW timing (more accurate than `start`).
    public var onset: Double?
    public init(text: String, start: Double, end: Double, onset: Double? = nil) {
        self.text = text; self.start = start; self.end = end; self.onset = onset
    }
}

public enum TranscriptAssembly {
    /// A pause at least this long after a sentence starts a new paragraph.
    public static let paragraphPause = 1.2
    /// A paragraph is also broken at the next sentence end once it's this long.
    public static let maxParagraphWords = 90

    /// Builds the words of a transcript from recognised chunks (in source order).
    /// With `levels` (the recording's loudness), word edges are matched to the audio
    /// (`WordTiming.refine`); `levelsStart` is the source time of the first level frame.
    public static func words(from chunks: [RecognizedChunk], levels: AudioChunker.Levels? = nil,
                             levelsStart: Double = 0, spoken: [Language] = []) -> [Word] {
        var words: [Word] = []
        for chunk in chunks.sorted(by: { $0.offset < $1.offset }) {
            let language = Language(code: chunk.languageCode, spoken: spoken)
            var chunkWords: [Word] = []
            var onsets: [Bool] = []
            for raw in chunk.words {
                let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !isNonSpeech(text) else { continue }
                // Punctuation on its own (",", ".") belongs to the previous word.
                if text.allSatisfy({ $0.isPunctuation }), let last = chunkWords.indices.last {
                    chunkWords[last].text += text
                    chunkWords[last].originalText += text
                    continue
                }
                let start = chunk.offset + (raw.onset ?? raw.start)
                let end = chunk.offset + max(raw.end, raw.start)
                chunkWords.append(Word(text: text, range: TimeRange(start, max(start, end)), language: language))
                onsets.append(raw.onset != nil)
            }
            // With onsets, a word lasts until the next one starts (refinement then finds the
            // pauses); the last word of the chunk keeps whisper's end.
            for i in chunkWords.indices where onsets[i] && i + 1 < chunkWords.count {
                chunkWords[i].range.end = max(chunkWords[i].range.start, chunkWords[i + 1].range.start)
            }
            words += chunkWords
        }
        // Keep words in order and non-overlapping (recogniser times can wobble).
        for i in words.indices.dropFirst() {
            let previous = words[i - 1].range
            if words[i].range.start < previous.start + 0.02 { words[i].range.start = previous.start + 0.02 }
            if words[i - 1].range.end > words[i].range.start { words[i - 1].range.end = words[i].range.start }
            if words[i].range.end < words[i].range.start { words[i].range.end = words[i].range.start }
        }
        if let levels { WordTiming.refine(&words, levels: levels, start: levelsStart) }
        markSentencesAndParagraphs(&words)
        return words
    }

    /// Sentence ends from punctuation; a paragraph starts after a sentence end followed by a
    /// long pause, or once a paragraph gets long.
    static func markSentencesAndParagraphs(_ words: inout [Word]) {
        var wordsInParagraph = 0
        for i in words.indices {
            words[i].sentenceEnd = endsSentence(words[i].text)
            if i == 0 {
                words[i].paragraphStart = true
            } else {
                let pause = words[i].range.start - words[i - 1].range.end
                let longParagraph = wordsInParagraph >= maxParagraphWords
                words[i].paragraphStart = words[i - 1].sentenceEnd && (pause >= paragraphPause || longParagraph)
            }
            wordsInParagraph = words[i].paragraphStart ? 1 : wordsInParagraph + 1
        }
    }

    /// Sets each sentence's language from its text. `detect` returns the language of a
    /// sentence, or nil when it can't tell (e.g. "OK."); those keep the previous sentence's.
    public static func tagLanguages(_ words: inout [Word], fallback: Language,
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
    /// The language of a recogniser's code, snapped to the user's `spoken` languages: the
    /// same language if they speak it, a close neighbour the recogniser often confuses with
    /// it (Slovak for Czech), and otherwise their first language.
    public init(code: String, spoken: [Language]) {
        let heard = Language(rawValue: code)
        let neighbours: [String: String] = ["sk": "cs", "cs": "sk", "nn": "no", "nb": "no", "no": "nb"]
        if spoken.contains(heard) || spoken.isEmpty {
            self = heard
        } else if let n = neighbours[heard.rawValue].map(Language.init(rawValue:)), spoken.contains(n) {
            self = n
        } else {
            self = spoken[0]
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
            // Markers are anchored to words too (without this they'd jump to 0:00).
            for m in videos[v].markers.indices {
                videos[v].markers[m].at = moved(videos[v].markers[m].at)
            }
        }
        transcripts[i] = Transcript(source: transcript.source, words: new, pauses: transcript.pauses)
    }
}

/// Whisper sometimes gets stuck repeating a phrase ("a je mi hodně výsledky, a je mi hodně
/// výsledky, …") instead of writing what was said. It happens most when it's told the wrong
/// language, e.g. an English chunk starting with "And…", which is also a Czech word ("a"), so it
/// carries on in made-up Czech. These checks spot such a chunk so it can be recognised again.
public enum WhisperLoops {
    /// How many words are extra copies of a phrase said three or more times in a row (a single
    /// word: four or more). Ordinary repeats ("stop, stop, stop", or a sentence started twice)
    /// don't count.
    public static func loopedWordCount(_ words: [String]) -> Int {
        // Compare words without case or punctuation.
        let w = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) }
            .filter { !$0.isEmpty }
        var extra = Set<Int>()
        for n in 1...8 where n * 3 <= w.count {
            var i = 0
            while i + n <= w.count {
                // How many times w[i..<i+n] is said back to back from here.
                var copies = 1
                while i + (copies + 1) * n <= w.count,
                      w[(i + copies * n)..<(i + (copies + 1) * n)] == w[i..<(i + n)] { copies += 1 }
                if copies >= (n == 1 ? 4 : 3) {
                    for k in (i + n)..<(i + copies * n) { extra.insert(k) }
                    i += copies * n
                } else {
                    i += 1
                }
            }
        }
        return extra.count
    }

    /// Whether a chunk's words look like a loop rather than speech.
    public static func isLooping(_ words: [String]) -> Bool { loopedWordCount(words) >= 6 }
}
