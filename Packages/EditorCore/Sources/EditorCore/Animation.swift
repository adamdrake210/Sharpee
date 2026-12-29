import Foundation

// AI animations (ANIM-001…): the AI writes a short animation as one self-contained HTML page;
// the app plays it frame by frame (WebKit) into a video with a transparent background, kept in
// the project, and shows it on a layer over the words it's about. This file is the part that
// needs no UI: placements, styles, what the AI is told, and the checks on what it wrote.

/// How an animation sits in the frame.
public enum AnimationPlacement: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Over the video, on a transparent background: the speaker stays in view.
    case over
    /// Fills the frame on its own background; the speaker isn't seen (still heard).
    case fullScreen

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .over: "Over the video"
        case .fullScreen: "Full screen"
        }
    }

    /// "over", "full screen", "fullscreen", "full"… (for the agent API).
    public init?(key: String) {
        let k = key.lowercased().filter { $0.isLetter }
        switch k {
        case "over", "overlay", "ontop": self = .over
        case "fullscreen", "full", "fullframe": self = .fullScreen
        default: return nil
        }
    }
}

/// What an animation on a layer was made from, kept on its item so it can be changed or made
/// again: what was asked, in which style and placement, and the page the AI wrote (a file in
/// the project, `animations/…html`). The item shows the video made from that page.
public struct AnimationInfo: Codable, Sendable, Hashable {
    /// What the user asked for ("a bar chart of the three numbers").
    public var request: String
    /// The style's name (`AnimationStyle.name`).
    public var style: String
    public var placement: AnimationPlacement
    /// The page, relative to the project package ("animations/Bar chart 2.html").
    public var page: String
    /// What it cost to make (USD, the latest request and any fix), 0 when unknown.
    public var cost: Double

    public init(request: String, style: String, placement: AnimationPlacement, page: String, cost: Double = 0) {
        self.request = request; self.style = style; self.placement = placement; self.page = page; self.cost = cost
    }
}

/// A look for animations (ANIM-002): a few colours, a font, a background and how things move,
/// plus anything else in words. Kept as a Markdown file per style, so it can be edited in
/// Settings, in any text editor, or by Claude Code:
///
///     ---
///     name: Clean
///     colours: #111111, #2ECC40, #FFFFFF
///     font: SF Pro Display
///     background: transparent
///     motion: snappy
///     ---
///     Anything else, e.g. "thick hand-drawn lines, no emoji".
public struct AnimationStyle: Sendable, Hashable, Identifiable {
    public enum Motion: String, Sendable, CaseIterable, Identifiable {
        case calm, snappy, playful
        public var id: String { rawValue }
        public var name: String { rawValue.capitalized }
        /// What it means, for the AI.
        var brief: String {
            switch self {
            case .calm: "calm: slow, smooth eases (0.6–1 s), gentle fades and slides, nothing bouncy"
            case .snappy: "snappy: quick ease-out moves (0.25–0.4 s), crisp, no bouncing"
            case .playful: "playful: springy overshoots, pops and wiggles, lively but readable"
            }
        }
    }

    public var name: String
    /// Colours to use, "#RRGGBB", most used first.
    public var colours: [String]
    /// A font installed on a Mac ("SF Pro Display", "Avenir Next", "Georgia").
    public var font: String
    /// "#RRGGBB" for a solid background behind full-screen animations; nil = transparent
    /// (full-screen animations then use the first colour).
    public var background: String?
    public var motion: Motion
    /// Anything else, in words.
    public var notes: String
    public var id: String { name }

    public init(name: String, colours: [String], font: String, background: String? = nil,
                motion: Motion = .snappy, notes: String = "") {
        self.name = name; self.colours = colours; self.font = font; self.background = background
        self.motion = motion; self.notes = notes
    }

    /// The style the app starts with.
    public static let clean = AnimationStyle(
        name: "Clean", colours: ["#111111", "#2ECC40", "#FFFFFF"], font: "SF Pro Display",
        background: "#111111", motion: .snappy,
        notes: "Simple flat shapes and clean lines. Short labels (at most 6 words at once), large and easy to read. No emoji.")

    /// The file's text.
    public var markdown: String {
        """
        ---
        name: \(name)
        colours: \(colours.joined(separator: ", "))
        font: \(font)
        background: \(background ?? "transparent")
        motion: \(motion.rawValue)
        ---
        \(notes)

        """
    }

    /// Reads a style file. Missing fields keep the Clean style's.
    public static func parse(_ text: String, fileName: String) -> AnimationStyle {
        var style = AnimationStyle.clean
        style.name = fileName
        style.notes = ""
        let lines = text.components(separatedBy: "\n")
        var bodyStart = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "name": if !value.isEmpty { style.name = value }
                case "colours", "colors":
                    let list = value.split(separator: ",").compactMap { hex(String($0)) }
                    if !list.isEmpty { style.colours = list }
                case "font": if !value.isEmpty { style.font = value }
                case "background": style.background = hex(value)
                case "motion": if let m = Motion(rawValue: value.lowercased()) { style.motion = m }
                default: break
                }
            }
            bodyStart = end + 1
        }
        style.notes = lines[bodyStart...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return style
    }

    /// "#2ecc40" or "2ECC40" → "#2ECC40"; nil for anything else (e.g. "transparent").
    public static func hex(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespaces).uppercased()
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, t.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + t
    }

    /// "Clean.md" (characters that can't be in a file name replaced).
    public var fileName: String {
        String(name.map { "/:\\".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespaces) + ".md"
    }

    /// The style, for the AI.
    var brief: String {
        var lines = [
            "Colours (use only these, most used first): \(colours.joined(separator: ", "))",
            "Font: \"\(font)\" (installed on the Mac; use it with a system fallback, e.g. font-family: \"\(font)\", -apple-system, sans-serif)",
            "Motion: \(motion.brief)",
        ]
        if let background { lines.append("Background for full-screen animations: \(background)") }
        if !notes.isEmpty { lines.append("Also: \(notes)") }
        return lines.map { "- " + $0 }.joined(separator: "\n")
    }
}

/// Everything the AI is told to make one animation (or change one), and how its answer is read.
public struct AnimationBrief: Sendable {
    /// One spoken word inside the animation's stretch, timed from the animation's start.
    public struct TimedWord: Sendable, Hashable {
        public var text: String
        public var time: Double
        public init(text: String, time: Double) { self.text = text; self.time = time }
    }

    public var request: String
    public var style: AnimationStyle
    public var placement: AnimationPlacement
    /// The page's size in CSS pixels: the video's frame (1920×1080, or 1080×1920 for a Short).
    public var width: Int
    public var height: Int
    public var duration: Double
    public var words: [TimedWord]
    /// Pictures the page may use, by their path relative to the page ("../media/logo512.png").
    public var images: [String]
    /// For "Change it…": the page as it is and what to change.
    public var previousPage: String?
    public var change: String?
    /// For a second try after the checks failed: what was wrong.
    public var problems: [String] = []

    public init(request: String, style: AnimationStyle, placement: AnimationPlacement, width: Int, height: Int,
                duration: Double, words: [TimedWord], images: [String] = [], previousPage: String? = nil, change: String? = nil) {
        self.request = request; self.style = style; self.placement = placement
        self.width = width; self.height = height; self.duration = duration; self.words = words
        self.images = images; self.previousPage = previousPage; self.change = change
    }

    /// The longest animation that can be made in one go (seconds).
    public static let maxDuration = 20.0

    /// The rules every page must follow (the system prompt).
    public var system: String {
        let d = String(format: "%.2f", duration)
        let placementRules: String
        switch placement {
        case .over:
            placementRules = """
            It plays OVER the video: the page background must be fully transparent \
            (html, body { background: transparent }), and only the animated elements are drawn. \
            The speaker is behind it, usually in the middle of the frame: keep their face clear \
            (use the sides, the top or the lower third), and give text a backing (a solid shape or a \
            strong shadow) so it reads over any picture.
            """
        case .fullScreen:
            placementRules = """
            It fills the WHOLE frame: paint an opaque background over every pixel \
            (\(style.background.map { "use \($0)" } ?? "use the style's first colour")); the video isn't seen while it plays.
            """
        }
        return """
        You make one short animation for a video editor, as a single self-contained HTML page. \
        The editor renders the page frame by frame into a video clip.

        THE PAGE
        - Exactly \(width)×\(height) CSS pixels: set html and body to that size with margin 0 and \
        overflow hidden. Nothing may extend past the edges.
        - It lasts \(d) seconds from when the page loads (time 0). Everything must have finished \
        moving by \(d) s and then hold its final state (use animation-fill-mode: forwards). \
        Leave about 0.3 s at the end with nothing moving.
        - \(placementRules)

        TIMING (important)
        The editor sets the page's clock itself, frame by frame, so animations must be driven only \
        by one of these:
        - CSS animations or transitions with explicit durations and delays (use animation-delay \
        for later beats; all start at time 0), or the Web Animations API (element.animate);
        - SVG animation elements (animate, animateTransform, animateMotion) with begin/dur;
        - or define window.render = function (t) { … } that draws the frame for time t (in \
        seconds) completely, the same every time for the same t (e.g. on a canvas). It is called \
        for every frame.
        Never use requestAnimationFrame, setTimeout, setInterval, Date or performance.now, and \
        nothing random unless it is seeded.

        OFFLINE
        The page has no internet: no external URLs, scripts, stylesheets or web fonts. Draw with \
        HTML, CSS and inline SVG. Use only the pictures listed (if any), by the paths given. No \
        audio, video or iframe elements.

        STYLE (the user's look; follow it)
        \(style.brief)

        ANSWER
        Return JSON: "name" (a 2–5 word label for the timeline, e.g. "Three steps chart") and \
        "html" (the complete page, starting with <!DOCTYPE html>).
        """
    }

    /// What to make (the user message).
    public var user: String {
        var parts: [String] = []
        if let previousPage, let change {
            parts.append("Change this animation as follows, keeping everything else as it is:\n\(change)")
            parts.append("It was made for: \(request)")
            parts.append("The current page:\n\(previousPage)")
        } else {
            parts.append("Make an animation of: \(request)")
        }
        parts.append(String(format: "Size: %d×%d. Length: %.2f s. Placement: %@.", width, height, duration, placement.name.lowercased()))
        if !words.isEmpty {
            let list = words.map { String(format: "%.2f %@", $0.time, $0.text) }.joined(separator: "\n")
            parts.append("""
            What the speaker says while it plays (seconds from the start, then the word). Time a beat to a \
            word only when the animation is about what's being said (e.g. a number appearing as it's \
            spoken); for a drawing or diagram, just pace it across the whole length.
            \(list)
            """)
        }
        if !images.isEmpty {
            parts.append("Pictures you may use (paths relative to the page):\n" + images.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !problems.isEmpty, let previousPage, change == nil {
            parts.append("Your last page had these problems; fix them:\n" + problems.map { "- " + $0 }.joined(separator: "\n"))
            parts.append("That page:\n\(previousPage)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The answer's shape (structured output).
    public static var schema: [String: Any] { [
        "type": "object",
        "properties": ["name": ["type": "string"], "html": ["type": "string"]],
        "required": ["name", "html"],
        "additionalProperties": false,
    ] }

    /// Reads the answer's text: (label, page), or nil if it isn't the JSON asked for.
    public static func parse(_ text: String) -> (name: String, html: String)? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let html = json["html"] as? String, !html.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let name = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (name.isEmpty ? "Animation" : String(name.prefix(40)), html)
    }

    /// What's wrong with a page before it's rendered, in words for the AI (empty: fine).
    public static func problems(in html: String) -> [String] {
        var found: [String] = []
        let lower = html.lowercased()
        if !lower.contains("<html") && !lower.contains("<body") && !lower.contains("<svg") {
            found.append("It isn't an HTML page.")
        }
        func matches(_ pattern: String) -> Bool {
            html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if matches(#"(src|href)\s*=\s*["']?\s*(https?:)?//"#) || matches(#"url\(\s*["']?\s*(https?:)?//"#) || matches(#"@import"#) {
            found.append("It loads something from the internet (an external URL, @import or web font); the page is offline.")
        }
        if matches(#"requestAnimationFrame|setTimeout|setInterval|Date\.now|new Date\b|performance\.now"#) {
            found.append("It uses the real clock (requestAnimationFrame, setTimeout, setInterval, Date or performance.now); use CSS animations, the Web Animations API, SVG animation or window.render(t) instead.")
        }
        if matches(#"<(audio|video|iframe)\b"#) {
            found.append("It has an audio, video or iframe element; draw everything instead.")
        }
        return found
    }
}

/// What an animation will roughly cost, shown before making one (ANIM-004).
public enum AnimationCost {
    /// Typical sizes of a request and its answer (the page plus the model's thinking).
    static let inputTokens = (low: 3_000.0, high: 6_000.0)
    static let outputTokens = (low: 8_000.0, high: 20_000.0)

    /// A range in USD from the model's price (per million tokens), or from what earlier
    /// animations cost once there are at least three.
    public static func estimate(price: (input: Double, output: Double), earlier: [Double] = []) -> (low: Double, high: Double) {
        let known = earlier.filter { $0 > 0 }
        if known.count >= 3 {
            let average = known.reduce(0, +) / Double(known.count)
            return (average * 0.75, average * 1.35)
        }
        return ((inputTokens.low * price.input + outputTokens.low * price.output) / 1_000_000,
                (inputTokens.high * price.input + outputTokens.high * price.output) / 1_000_000)
    }

    /// "about $0.17–0.42", times `count` (several versions).
    public static func text(_ range: (low: Double, high: Double), count: Int = 1) -> String {
        let n = Double(max(1, count))
        return String(format: "about $%.2f–%.2f", range.low * n, range.high * n)
    }
}
