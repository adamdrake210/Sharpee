import Foundation

/// A teleprompter script (REC-011): its words, and the short pieces (sentences, or parts of
/// long ones) the prompter shows and scrolls by.
public struct PrompterScript: Equatable, Sendable {
    public struct Word: Equatable, Sendable {
        /// As written, with its punctuation ("Hello,").
        public let text: String
        /// For matching against what was heard: lower case, no accents or punctuation ("hello").
        /// Empty for things that aren't said ("—").
        public let key: String
    }

    public let words: [Word]
    /// The pieces, as ranges of word numbers, in order.
    public let chunks: [Range<Int>]
    /// Which pieces begin a new paragraph (the prompter leaves a gap before them).
    public let startsParagraph: [Bool]

    /// A piece longer than this ends at its next comma.
    static let commaBreak = 9
    /// … and one with no comma at all ends here.
    static let hardBreak = 16

    public init(_ text: String) {
        var words: [Word] = [], chunks: [Range<Int>] = [], starts: [Bool] = []
        for paragraph in text.components(separatedBy: .newlines) {
            let parts = paragraph.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !parts.isEmpty else { continue }
            var start = words.count, first = true
            for part in parts {
                words.append(Word(text: part, key: Self.key(part)))
                let length = words.count - start
                let last = part.last.map(String.init) ?? ""
                if ".!?".contains(last) || (",;:–—".contains(last) && length >= Self.commaBreak) || length >= Self.hardBreak {
                    chunks.append(start..<words.count); starts.append(first)
                    start = words.count; first = false
                }
            }
            if start < words.count { chunks.append(start..<words.count); starts.append(first) }
        }
        self.words = words
        self.chunks = chunks
        self.startsParagraph = starts
    }

    /// The piece containing word `index` (the last piece past the end).
    public func chunk(containing index: Int) -> Int {
        guard !chunks.isEmpty else { return 0 }
        return chunks.firstIndex { $0.contains(index) } ?? (index < 0 ? 0 : chunks.count - 1)
    }

    /// A word ready for matching: lower case, without accents or punctuation ("Říkám," → "rikam").
    public static func key(_ word: String) -> String {
        let folded = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Follows a reader through a script from what speech recognition hears (REC-011), so the
/// prompter scrolls with them: on when they read on, still when they pause or ad-lib, and back
/// when they start a sentence again.
public enum ScriptFollower {
    /// How many of the last words heard are matched against the script.
    static let tail = 6
    /// How far back and ahead of where the reader is to look for those words.
    static let lookBack = 40, lookAhead = 80

    /// Where the reader is now (the number of the next word to say), given the words heard so
    /// far (the latest last) and where they were. Unchanged if what was heard isn't in the script.
    public static func position(heard: [String], current: Int, in script: PrompterScript) -> Int {
        let heardKeys = Array(heard.map(PrompterScript.key).filter { !$0.isEmpty }.suffix(tail))
        guard let lastHeard = heardKeys.last else { return current }
        // The script's said words (skipping "—" and the like), and where `current` falls among them.
        let said = script.words.indices.filter { !script.words[$0].key.isEmpty }
        let keys = said.map { script.words[$0].key }
        let here = said.firstIndex { $0 >= current } ?? said.count

        var best: (end: Int, score: Int)?
        for end in max(0, here - lookBack)..<min(keys.count, here + lookAhead) where keys[end] == lastHeard {
            let score = matches(heardKeys, endingAt: end, in: keys)
            // Going back or jumping far ahead needs more to go on than reading on does
            // (common words like "the" are everywhere).
            let distance = end + 1 - here
            let needed = heardKeys.count == 1 ? 1 : (distance < 0 || distance > 12 ? 3 : 2)
            guard score >= needed, distance >= -lookBack else { continue }
            if heardKeys.count == 1, distance != 0 && distance != 1 { continue }   // a lone word: only the very next one
            // The best match; on a tie, the one nearest to where the reader is (ahead first).
            if let b = best {
                let bDistance = b.end + 1 - here
                if score < b.score { continue }
                if score == b.score, abs(distance) > abs(bDistance) || (abs(distance) == abs(bDistance) && distance < bDistance) { continue }
            }
            best = (end, score)
        }
        guard let best else { return current }
        return said[best.end] + 1
    }

    /// How many of `heard` line up with the script's words ending at `end`, walking back and
    /// allowing for one word missed or one extra (mis-heard or ad-libbed) word at a time.
    static func matches(_ heard: [String], endingAt end: Int, in keys: [String]) -> Int {
        var h = heard.count - 1, k = end, score = 0
        while h >= 0, k >= 0 {
            if heard[h] == keys[k] {
                score += 1; h -= 1; k -= 1
            } else if k > 0, heard[h] == keys[k - 1] {
                k -= 1                                  // a script word wasn't heard
            } else if h > 0, heard[h - 1] == keys[k] {
                h -= 1                                  // an extra word was heard
            } else {
                h -= 1; k -= 1
            }
        }
        return score
    }
}
