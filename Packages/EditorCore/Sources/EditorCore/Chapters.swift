import Foundation

/// YouTube chapter timestamps for the description (TXT-004), from the video's titles: every
/// title on the video starts a chapter named by its text (unless its "Use as chapter" is
/// off). If the first one isn't at the very start, "0:00 Intro" comes first, as YouTube needs.
public enum Chapters {
    public struct Chapter: Sendable, Hashable {
        public let time: Double
        public let name: String
    }

    public static func list(_ resolved: ResolvedVideo) -> [Chapter] {
        var found: [Chapter] = []
        for layer in resolved.video.layers {
            for item in layer.items {
                guard case .title(let text, _) = item.content, item.chapter != false,
                      let t = resolved.itemTimes[item.id] else { continue }
                let name = text.split(whereSeparator: \.isNewline).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { found.append(Chapter(time: t.start, name: name)) }
            }
        }
        found.sort { $0.time < $1.time }
        // Two titles at the same moment: one chapter.
        var out: [Chapter] = []
        for c in found where out.last.map({ c.time - $0.time >= 1 }) ?? true { out.append(c) }
        if let first = out.first, first.time >= 1 { out.insert(Chapter(time: 0, name: "Intro"), at: 0) }
        else if let first = out.first { out[0] = Chapter(time: 0, name: first.name) }
        return out
    }

    /// "0:00 Intro\n1:42 Why Czech is hard\n…" (h:mm:ss once the video is an hour long).
    public static func text(_ chapters: [Chapter], duration: Double) -> String {
        chapters.map { stamp($0.time, long: duration >= 3600) + " " + $0.name }.joined(separator: "\n")
    }

    static func stamp(_ t: Double, long: Bool) -> String {
        let s = Int(t)                                       // YouTube links to whole seconds
        return long ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                    : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Why YouTube won't show these as chapters, if it won't: it wants at least three, the
    /// first at 0:00, each at least 10 seconds long.
    public static func problems(_ chapters: [Chapter], duration: Double) -> [String] {
        var out: [String] = []
        if chapters.count < 3 { out.append("YouTube needs at least 3 chapters (there \(chapters.count == 1 ? "is 1" : "are \(chapters.count)")). Each title on the video is a chapter.") }
        let ends = chapters.dropFirst().map(\.time) + [duration]
        let short = zip(chapters, ends).filter { $1 - $0.time < 10 }.map(\.0.name)
        if !short.isEmpty { out.append("YouTube needs each chapter to be at least 10 seconds long. Too short: " + short.map { "“\($0)”" }.joined(separator: ", ") + ".") }
        return out
    }
}
