import Foundation

/// Subtitles from the edited transcript (CAP-006: SRT next to the export).
///
/// Kept words are grouped into short cues: a cue ends at a sentence end, before a pause, or
/// when it gets too long to read comfortably. Times are timeline times, so the cues follow
/// every cut. Corrected words use their corrected text.
public enum Subtitles {
    public struct Cue: Sendable, Hashable {
        public var time: TimeRange
        public var text: String
    }

    /// A cue is closed when it reaches this many characters…
    public static let maxCharacters = 84          // two lines of ~42
    /// …or lasts this long…
    public static let maxDuration = 6.0
    /// …or a pause at least this long follows.
    public static let breakPause = 0.6
    /// A cue stays on screen at least this long (unless the next one starts sooner).
    public static let minDuration = 1.0

    public static func cues(project: Project, video: Video) -> [Cue] {
        let resolved = ResolvedVideo(project: project, video: video)
        var words: [(time: TimeRange, word: Word)] = []
        for id in resolved.keptWords {
            if let t = resolved.wordTimes[id], let w = project.word(id)?.word { words.append((t, w)) }
        }
        var cues: [Cue] = []
        var current: [(time: TimeRange, word: Word)] = []
        func close() {
            guard let first = current.first, let last = current.last else { return }
            cues.append(Cue(time: TimeRange(first.time.start, last.time.end),
                            text: current.map(\.word.text).joined(separator: " ")))
            current = []
        }
        for (i, w) in words.enumerated() {
            // Don't start a cue that would run too long with this word.
            let length = current.map(\.word.text.count).reduce(0, +) + current.count + w.word.text.count
            if let first = current.first, length > maxCharacters || w.time.end - first.time.start > maxDuration {
                close()
            }
            current.append(w)
            let pauseAfter = i + 1 < words.count ? words[i + 1].time.start - w.time.end : .infinity
            if w.word.sentenceEnd || pauseAfter >= breakPause { close() }
        }
        close()
        // Short cues stay up a little longer, but never overlap the next one.
        for i in cues.indices where cues[i].time.duration < minDuration {
            let limit = i + 1 < cues.count ? cues[i + 1].time.start : .infinity
            cues[i].time.end = min(cues[i].time.start + minDuration, limit)
        }
        return cues
    }

    /// SubRip text: numbered cues with "00:01:02,345 --> 00:01:04,000" times.
    public static func srt(_ cues: [Cue]) -> String {
        func stamp(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        return cues.enumerated().map { i, cue in
            "\(i + 1)\n\(stamp(cue.time.start)) --> \(stamp(cue.time.end))\n\(lines(cue.text))\n"
        }.joined(separator: "\n")
    }

    /// Splits long cue text into two lines near the middle, at a space.
    static func lines(_ text: String) -> String {
        guard text.count > maxCharacters / 2 else { return text }
        let chars = Array(text)
        let middle = chars.count / 2
        let spaces = chars.indices.filter { chars[$0] == " " }
        guard let split = spaces.min(by: { abs($0 - middle) < abs($1 - middle) }) else { return text }
        return String(chars[..<split]) + "\n" + String(chars[(split + 1)...])
    }
}
