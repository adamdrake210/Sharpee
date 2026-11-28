import Foundation

/// Find & replace across every transcript in the project (TXT-009), e.g. every "check" →
/// "Czech". Like correcting a word (TXT-006) it only changes text: nothing is cut or re-timed.
///
/// A search can be one word or a short phrase. Words are compared without the punctuation
/// around them ("check," matches "check" and keeps its comma), ignoring case unless asked.
public struct FindReplace: Sendable {
    public var query: String
    public var matchCase = false
    /// Off: also matches inside words ("check" in "checking").
    public var wholeWords = true

    public init(query: String, matchCase: Bool = false, wholeWords: Bool = true) {
        self.query = query; self.matchCase = matchCase; self.wholeWords = wholeWords
    }

    /// One match: consecutive words of one transcript.
    public struct Match: Sendable, Hashable {
        public let words: [WordID]
    }

    private var queryWords: [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Every match, in transcript order (recordings in project order).
    public func matches(in project: Project) -> [Match] {
        project.transcripts.flatMap { t in matchRanges(in: t.words).map { Match(words: t.words[$0].map(\.id)) } }
    }

    /// Where the matches are in a list of words (positions, not overlapping).
    func matchRanges(in words: [Word]) -> [Range<Int>] {
        let q = queryWords
        guard !q.isEmpty, words.count >= q.count else { return [] }
        var found: [Range<Int>] = []
        var i = 0
        while i <= words.count - q.count {
            if (0..<q.count).allSatisfy({ k in wordMatches(words[i + k].text, q[k], position: k, of: q.count) }) {
                found.append(i..<(i + q.count))
                i += q.count
            } else {
                i += 1
            }
        }
        return found
    }

    /// Replaces every match in a list of words directly (for a transcript that's just been
    /// made, before it's in the project). Returns how many matches were replaced.
    @discardableResult
    public func replace(in words: inout [Word], with replacement: String) -> Int {
        let r = replacement.split(whereSeparator: \.isWhitespace).map(String.init)
        let q = queryWords
        guard !r.isEmpty, r.count >= q.count else { return 0 }
        let ranges = matchRanges(in: words)
        for range in ranges {
            for (k, i) in range.enumerated() {
                let new = k == range.count - 1 ? r[k...].joined(separator: " ") : r[k]
                words[i].text = replaced(words[i].text, query: q[k], with: new, position: k, of: q.count)
            }
        }
        return ranges.count
    }

    /// The corrections that replace every match with `replacement`: one per word, in place,
    /// keeping each word's punctuation. A replacement with more words than the match puts the
    /// extra words into the last word; fewer words isn't possible (a word can't be emptied:
    /// cut it instead), so those matches are left alone.
    public func corrections(in project: Project, replacement: String) -> [EditOperation] {
        let r = replacement.split(whereSeparator: \.isWhitespace).map(String.init)
        let q = queryWords
        guard !r.isEmpty, r.count >= q.count else { return [] }
        let byID = Dictionary(project.transcripts.flatMap(\.words).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ops: [EditOperation] = []
        for match in matches(in: project) {
            for (k, id) in match.words.enumerated() {
                guard let word = byID[id] else { continue }
                // The last word of the match takes any extra replacement words.
                let new = k == match.words.count - 1 ? r[k...].joined(separator: " ") : r[k]
                let text = replaced(word.text, query: q[k], with: new, position: k, of: q.count)
                if text != word.text { ops.append(.correctWord(id, text: text)) }
            }
        }
        return ops
    }

    /// Whether the replacement has too few words for the search (see `corrections`).
    public func replacementTooShort(_ replacement: String) -> Bool {
        let n = replacement.split(whereSeparator: \.isWhitespace).count
        return n > 0 && n < queryWords.count
    }

    // MARK: Matching one word

    /// "„Check," → ("„", "Check", ",").
    public static func split(_ text: String) -> (lead: Substring, core: Substring, trail: Substring) {
        let isPunct: (Character) -> Bool = { $0.isPunctuation || $0.isSymbol }
        let start = text.firstIndex { !isPunct($0) } ?? text.endIndex
        let end = text.lastIndex { !isPunct($0) }.map { text.index(after: $0) } ?? start
        return (text[..<start], text[start..<max(start, end)], text[max(start, end)...])
    }

    private var options: String.CompareOptions { matchCase ? [] : [.caseInsensitive] }

    /// In a phrase, only the first word may have text before the match and only the last word
    /// text after it (when not matching whole words).
    private func wordMatches(_ text: String, _ q: String, position k: Int, of n: Int) -> Bool {
        let core = String(Self.split(text).core)
        if wholeWords || n > 1 {
            if wholeWords { return core.compare(q, options: options) == .orderedSame }
            // A phrase inside words: "…check republic…" in "rechecked republic"
            if k == 0 { return core.range(of: q, options: options.union(.backwards)).map { $0.upperBound == core.endIndex } ?? false }
            if k == n - 1 { return core.range(of: q, options: options.union(.anchored)) != nil }
            return core.compare(q, options: options) == .orderedSame
        }
        return core.range(of: q, options: options) != nil
    }

    private func replaced(_ text: String, query q: String, with new: String, position k: Int, of n: Int) -> String {
        let (lead, core, trail) = Self.split(text)
        var c = String(core)
        if wholeWords {
            c = Self.matchingCapital(new, like: c, keepAsTyped: matchCase)
        } else if let range = c.range(of: q, options: options.union(k == 0 && n > 1 ? .backwards : [])) {
            c.replaceSubrange(range, with: Self.matchingCapital(new, like: String(c[range]), keepAsTyped: matchCase))
        }
        return String(lead) + c + String(trail)
    }

    /// When case is ignored, a match at the start of a sentence ("Check") keeps its capital:
    /// "check" → "czech" gives "Czech" there.
    static func matchingCapital(_ new: String, like old: String, keepAsTyped: Bool) -> String {
        guard !keepAsTyped, let o = old.first, let n = new.first, o.isUppercase, n.isLowercase else { return new }
        return n.uppercased() + new.dropFirst()
    }
}
