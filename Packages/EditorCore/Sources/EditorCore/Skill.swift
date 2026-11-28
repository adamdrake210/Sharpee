import Foundation

/// An editing skill (AI-001): written instructions the AI reads before a kind of edit, e.g.
/// "Shorts editing": how long, what makes a good hook, captions, titles. Kept as a Markdown
/// file per skill, so it can be edited in Settings, in any text editor, or by Claude Code:
///
///     ---
///     name: Shorts editing
///     use when: making or editing a YouTube Short
///     ---
///     The instructions…
public struct Skill: Sendable, Hashable, Identifiable {
    public var name: String
    /// When the AI should read it (shown to the AI in the list of skills).
    public var useWhen: String
    public var body: String
    public var id: String { name }

    public init(name: String, useWhen: String, body: String) {
        self.name = name; self.useWhen = useWhen; self.body = body
    }

    /// The file's text.
    public var markdown: String {
        "---\nname: \(name)\nuse when: \(useWhen.replacingOccurrences(of: "\n", with: " "))\n---\n\(body)\n"
    }

    /// Reads a skill file. Without the header, the whole text is the instructions and the
    /// file name is the name.
    public static func parse(_ text: String, fileName: String) -> Skill {
        let lines = text.components(separatedBy: "\n")
        var name = fileName, useWhen = "", bodyStart = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "name", !value.isEmpty { name = value }
                if key == "use when" || key == "description" { useWhen = value }
            }
            bodyStart = end + 1
        }
        let body = lines[bodyStart...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Skill(name: name, useWhen: useWhen, body: body)
    }

    /// A file name for the skill: "Shorts editing.md" (characters that can't be in a file name replaced).
    public var fileName: String {
        let clean = name.map { "/:\\".contains($0) ? "-" : $0 }
        return String(clean).trimmingCharacters(in: .whitespaces) + ".md"
    }

    /// The skill the app starts with, to be rewritten by the user.
    public static let shortsStarter = Skill(
        name: "Shorts editing",
        useWhen: "making or editing a YouTube Short (a vertical clip from the long-form)",
        body: """
        # How I like my Shorts

        - Length: 30–60 seconds. Shorter is better if the moment is complete.
        - Open with the hook: the most surprising or opinionated line, even if it comes later in the \
        video. No "Ahoj, today I want to talk about…" openings.
        - Use whole sentences that make sense without the rest of the video. End on a punchline or a \
        clear thought, not mid-story.
        - One idea per Short. If a moment needs context, include the one sentence that gives it.
        - Cut long pauses, "ehm"s and false starts inside the chosen stretch.
        - Captions on the whole Short, word by word, in my default caption style.
        - A title at the start only if the hook needs it (2–5 words).
        - Name the Short after its topic (e.g. "Why Czech healthcare is great").
        """)
}
