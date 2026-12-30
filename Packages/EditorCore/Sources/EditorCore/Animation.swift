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
    /// Fills the frame; the speaker shrinks to a round picture in the bottom-right corner.
    case headshot
    /// Side by side: the speaker slides to the left half, the animation fills the right half.
    case speakerLeft
    /// Side by side: the speaker on the right half, the animation on the left.
    case speakerRight
    /// Stacked (a Short): the speaker in the top half, the animation in the bottom half.
    case speakerTop
    /// Stacked (a Short): the animation on top, the speaker below.
    case speakerBottom

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .over: "Over the video"
        case .fullScreen: "Full screen"
        case .headshot: "Full screen + headshot"
        case .speakerLeft: "Side by side, speaker left"
        case .speakerRight: "Side by side, speaker right"
        case .speakerTop: "Stacked, speaker on top"
        case .speakerBottom: "Stacked, speaker below"
        }
    }
    /// The name the agent API uses ("full screen", "speaker left").
    public var key: String {
        switch self {
        case .over: "over"
        case .fullScreen: "full screen"
        case .headshot: "headshot"
        case .speakerLeft: "speaker left"
        case .speakerRight: "speaker right"
        case .speakerTop: "speaker top"
        case .speakerBottom: "speaker bottom"
        }
    }

    /// "over", "full screen", "fullscreen", "headshot", "speaker left", "side by side right"…
    /// (for the agent API).
    public init?(key: String) {
        let k = key.lowercased().filter { $0.isLetter }
        switch k {
        case "over", "overlay", "ontop": self = .over
        case "fullscreen", "full", "fullframe": self = .fullScreen
        case "headshot", "fullscreenheadshot", "fullscreenwithheadshot", "corner", "bubble": self = .headshot
        case "speakerleft", "sidebysideleft", "sidebysidespeakerleft", "left": self = .speakerLeft
        case "speakerright", "sidebysideright", "sidebysidespeakerright", "right": self = .speakerRight
        case "speakertop", "stackedtop", "stackedspeakerontop", "speakerontop", "speakerabove", "top": self = .speakerTop
        case "speakerbottom", "stackedbottom", "stackedspeakerbelow", "speakerbelow", "speakeronbottom", "bottom": self = .speakerBottom
        default: return nil
        }
    }

    /// Whether it puts the speaker beside the animation (each gets half of the frame's width).
    public var isSideBySide: Bool { self == .speakerLeft || self == .speakerRight }
    /// Whether it puts the speaker above or below the animation (half the height each).
    public var isStacked: Bool { self == .speakerTop || self == .speakerBottom }
    /// Side by side or stacked: the frame shared between the speaker and the animation.
    public var isSplit: Bool { isSideBySide || isStacked }
    /// Whether the speaker's picture is moved while it plays (and glides there and back).
    public var movesSpeaker: Bool { self == .headshot || isSplit }
    /// Side by side needs a landscape frame, stacked a vertical one (a Short).
    public func fits(_ canvas: Canvas) -> Bool {
        isSideBySide ? !canvas.isVertical : isStacked ? canvas.isVertical : true
    }
    /// The same idea for a frame of another shape: side by side becomes stacked in a Short
    /// (speaker left → on top) and back.
    public func fitted(to canvas: Canvas) -> AnimationPlacement {
        guard !fits(canvas) else { return self }
        switch self {
        case .speakerLeft: return .speakerTop
        case .speakerRight: return .speakerBottom
        case .speakerTop: return .speakerLeft
        case .speakerBottom: return .speakerRight
        default: return self
        }
    }

    /// The page's size in pixels for a frame of `canvas`: half the width side by side, half
    /// the height stacked.
    public func pageSize(canvas: Canvas) -> (width: Int, height: Int) {
        isSideBySide ? (canvas.width / 2, canvas.height)
            : isStacked ? (canvas.width, canvas.height / 2) : (canvas.width, canvas.height)
    }

    /// Where the animation's clip sits once it's in place.
    public var transform: Transform {
        switch self {
        case .speakerLeft: Transform(x: 0.5, y: 0, scale: 0.5)
        case .speakerRight: Transform(x: 0, y: 0, scale: 0.5)
        case .speakerTop: Transform(x: 0, y: 0.5, scale: 1)
        case .speakerBottom: Transform(x: 0, y: 0, scale: 1)
        default: Transform(x: 0, y: 0, scale: 1)
        }
    }

    /// How long the speaker takes to move into place (and back at the end), seconds.
    public static let glide = 0.4

    /// How far the layout is in place `t` seconds into an animation lasting `duration`:
    /// 0 = the plain video, 1 = in place. Eases (smoothstep) over `glide` at both ends; a short
    /// animation glides for at most a quarter of its length each way.
    public static func progress(at t: Double, duration: Double) -> Double {
        let g = min(glide, duration / 4)
        guard g > 0 else { return 1 }
        let p = min(1, max(0, min(t, duration - t) / g))
        return p * p * (3 - 2 * p)
    }

    /// Side by side or stacked at `progress`, along the split (across for side by side, down
    /// for stacked, as fractions of the frame): where the speaker's box starts and how long it
    /// is, and where the animation (half the frame) starts. The speaker's box shrinks from the
    /// whole frame to half as the animation slides in beside it, so between them they always
    /// cover the frame.
    public func split(progress p: Double) -> (speakerStart: Double, speakerLength: Double, animationStart: Double) {
        let l = 1 - 0.5 * p
        return self == .speakerRight || self == .speakerBottom ? (1 - l, l, 1 - l - 0.5) : (0, l, l)
    }

    /// The headshot's circle, in pixels from the top-left of a frame of `canvas`.
    public static func headshotBox(canvas: Canvas) -> (x: Double, y: Double, size: Double) {
        let short = Double(min(canvas.width, canvas.height))
        let size = 0.4 * short, margin = 0.05 * short
        return (Double(canvas.width) - margin - size, Double(canvas.height) - margin - size, size)
    }

    /// The part of the speaker's picture shown in the headshot (a square, pixels from the
    /// top-left): around where a speaker's face usually is, a little above the middle.
    public static func headshotSource(canvas: Canvas) -> (x: Double, y: Double, size: Double) {
        let w = Double(canvas.width), h = Double(canvas.height)
        let size = 0.75 * min(w, h)
        let x = (w - size) / 2
        let y = min(h - size, max(0, 0.42 * h - size / 2))
        return (x, y, size)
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
    /// When several versions were made to choose from (AI-017): each one's page and clip, in
    /// order. The item shows the one whose page is `page`. nil = just the one.
    public var versions: [Version]?
    /// Stock pictures fetched for it (Pixabay), as listed to the AI, so a change or a fresh
    /// attempt gets the same ones. nil = none.
    public var stock: [StockPicture]?

    /// One of the versions made: its page, its clip, and its label for the timeline.
    public struct Version: Codable, Sendable, Hashable {
        public var page: String
        public var source: SourceID
        public var name: String
        public init(page: String, source: SourceID, name: String) { self.page = page; self.source = source; self.name = name }
    }

    public init(request: String, style: String, placement: AnimationPlacement, page: String, cost: Double = 0,
                versions: [Version]? = nil, stock: [StockPicture]? = nil) {
        self.request = request; self.style = style; self.placement = placement; self.page = page; self.cost = cost
        self.versions = versions; self.stock = stock
    }

    /// Which version shows (0-based), if there are several.
    public var currentVersion: Int? { versions?.firstIndex { $0.page == page } }
}

/// A stock picture an animation may use, downloaded into the project's animations folder.
public struct StockPicture: Codable, Sendable, Hashable {
    /// From the page ("stock/pixabay-123.jpg": the page is in the animations folder too).
    public var path: String
    /// What it shows, in Pixabay's tags ("castle, prague, night").
    public var tags: String
    public var width: Int
    public var height: Int
    public init(path: String, tags: String, width: Int, height: Int) {
        self.path = path; self.tags = tags; self.width = width; self.height = height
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
    /// The page's size in CSS pixels: the video's frame (1920×1080, or 1080×1920 for a Short),
    /// or half of it side by side (`AnimationPlacement.pageSize`).
    public var width: Int
    public var height: Int
    public var duration: Double
    public var words: [TimedWord]
    /// Pictures the page may use, by their path relative to the page ("../media/logo512.png").
    public var images: [String]
    /// Stock pictures fetched for this animation (AI-017).
    public var stock: [StockPicture] = []
    /// For "Change it…": the page as it is and what to change.
    public var previousPage: String?
    public var change: String?
    /// For a second try after the checks failed: what was wrong.
    public var problems: [String] = []
    /// When several versions are made at once (AI-017): which one this is and how many, so
    /// each takes a different approach.
    public var version: (number: Int, of: Int)?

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
        let background = style.background.map { "use \($0)" } ?? "use the style's first colour"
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
            (\(background)); the video isn't seen while it plays.
            """
        case .headshot:
            let box = AnimationPlacement.headshotBox(canvas: Canvas(width: width, height: height))
            placementRules = """
            It fills the WHOLE frame: paint an opaque background over every pixel \
            (\(background)). The speaker is shown on top of it as a round picture in the \
            bottom-right corner: a circle \(Int(box.size)) px across whose box starts at x \(Int(box.x)), \
            y \(Int(box.y)). Keep that corner empty (nothing important within about 40 px of the circle).
            """
        case .speakerLeft, .speakerRight, .speakerTop, .speakerBottom:
            let (side, own) = switch placement {
            case .speakerLeft: ("left", "right")
            case .speakerRight: ("right", "left")
            case .speakerTop: ("top", "bottom")
            default: ("bottom", "top")
            }
            placementRules = """
            It fills the \(own) half of the frame, \(placement.isStacked ? (own == "top" ? "above" : "below") : "beside") the speaker (who is in the \(side) half). \
            The page is that half: paint an opaque background over every pixel (\(background)). \
            The panel slides in from the \(own) edge at the start, so don't add your own entrance \
            for the whole panel; start the content after about 0.4 s.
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
            if let version, version.of > 1 {
                let approach = ["the most straightforward way to show it",
                                "a clearly different approach from the obvious one (another layout, metaphor or way of building it up)",
                                "a bold, surprising take (still clear and in the style)"]
                parts.append("This is version \(version.number) of \(version.of), made side by side for the user to choose from: use \(approach[min(version.number - 1, approach.count - 1)]).")
            }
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
        if !stock.isEmpty {
            parts.append("""
            Stock photos fetched for this animation (paths relative to the page, then what they show and their size). \
            Use one or more where they help tell it (e.g. as a background, a framed photo, or revealed in a shape), \
            cropped with object-fit: cover; leave out any that don't fit:
            """ + "\n" + stock.map { "- \($0.path): \($0.tags) (\($0.width)×\($0.height))" }.joined(separator: "\n"))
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
