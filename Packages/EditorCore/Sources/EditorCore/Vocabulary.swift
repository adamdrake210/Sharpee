import Foundation

/// The user's custom vocabulary (TXT-010): names, foreign words and tech terms the transcriber
/// should spell right. Shared by every project (the app stores it in its preferences).
///
/// - Every term is given to whisper as a hint ("prompt"), so it tends to write them correctly.
/// - A term can list what whisper often writes instead ("check" for "Czech"); those are fixed
///   automatically after transcribing, as text-only corrections.
public struct Vocabulary: Codable, Sendable, Hashable {
    public struct Entry: Codable, Sendable, Hashable, Identifiable {
        public var id = UUID()
        /// The right spelling, e.g. "Czech" or "Brno".
        public var term: String
        /// What it's often misheard as, e.g. ["check"]. Fixed automatically.
        public var misheardAs: [String]
        public init(term: String, misheardAs: [String] = []) { self.term = term; self.misheardAs = misheardAs }
    }

    public var entries: [Entry] = []
    public init(entries: [Entry] = []) { self.entries = entries }

    /// The hint for whisper: the terms, comma-separated. whisper only reads about half its
    /// context (≈ 220 tokens) of prompt, so it's kept to ~600 characters; the first terms win.
    public var prompt: String? {
        var out = ""
        for e in entries {
            let t = e.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            let next = out.isEmpty ? t : out + ", " + t
            if next.count > 600 { break }
            out = next
        }
        return out.isEmpty ? nil : out + "."
    }

    /// The automatic fixes, as find & replace searches (whole words, case ignored).
    var fixes: [(search: FindReplace, replacement: String)] {
        entries.flatMap { e in
            e.misheardAs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.compare(e.term, options: .caseInsensitive) != .orderedSame }
                .map { (FindReplace(query: $0), e.term) }
        }
    }

    /// Fixes a freshly made transcript. The words keep what was heard in `originalText`.
    /// Returns how many fixes were made.
    @discardableResult
    public func correct(_ words: inout [Word]) -> Int {
        fixes.reduce(0) { n, fix in n + fix.search.replace(in: &words, with: fix.replacement) }
    }

    /// The same fixes for transcripts already in a project, as text-only corrections (one
    /// undoable edit when performed together).
    public func corrections(in project: Project) -> [EditOperation] {
        var p = project
        var ops: [EditOperation] = []
        for fix in fixes {
            let batch = fix.search.corrections(in: p, replacement: fix.replacement)
            for op in batch { try? p.apply(op) }        // later fixes see earlier ones
            ops += batch
        }
        return ops
    }

    /// Adds a term (or adds to its "misheard as" list if it's already there).
    public mutating func add(_ term: String, misheardAs: [String] = []) {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let heard = misheardAs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.compare(t, options: .caseInsensitive) != .orderedSame }
        if let i = entries.firstIndex(where: { $0.term == t }) {
            for h in heard where !entries[i].misheardAs.contains(h) { entries[i].misheardAs.append(h) }
        } else {
            entries.append(Entry(term: t, misheardAs: heard))
        }
    }
}
