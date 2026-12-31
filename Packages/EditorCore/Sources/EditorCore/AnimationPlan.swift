import Foundation

/// An animation plan for a whole video (ANIM-005): the AI reads the transcript (and the user's
/// markers) and suggests where animations go, how each is placed and what it shows. The user
/// changes, unticks or removes rows, then has them all made at once. Nothing is spent on
/// animations until then; only the plan itself is a (small) AI request.
public enum AnimationPlan {
    /// The shortest and longest animation a plan suggests (the longest is what one animation can be).
    public static let shortest = 2.0
    public static var longest: Double { AnimationBrief.maxDuration }

    /// One suggested animation. Times are on the timeline (seconds), snapped to the words they
    /// cover; `from`/`to` are those words, so the row stays at the same speech if something
    /// earlier is cut before it's made.
    public struct Entry: Identifiable, Hashable, Sendable {
        public var id = UUID()
        public var start: Double
        public var end: Double
        public var placement: AnimationPlacement
        /// What to show, for the animator (self-contained: the numbers and terms are in it).
        public var request: String
        /// Words to find stock pictures for, or "" for none.
        public var stock: String
        /// The marker it carries out, if it came from one.
        public var marker: MarkerID?
        /// Whether to make it (unticked rows are kept but skipped).
        public var include = true
        public var from: WordID?
        public var to: WordID?
        /// The words it covers, to show in the list.
        public var quote = ""

        public init(start: Double, end: Double, placement: AnimationPlacement, request: String, stock: String = "", marker: MarkerID? = nil) {
            self.start = start; self.end = end; self.placement = placement; self.request = request; self.stock = stock; self.marker = marker
        }
    }

    /// A spoken word on the timeline, for the transcript the AI reads and for snapping.
    public struct TimedWord: Sendable {
        public var id: WordID
        public var text: String
        public var start: Double
        public var end: Double
        public init(id: WordID, text: String, start: Double, end: Double) { self.id = id; self.text = text; self.start = start; self.end = end }
    }

    /// A marker still to do, as the AI sees it.
    public struct PlanMarker: Sendable {
        public var id: MarkerID
        public var time: Double
        public var note: String
        public init(id: MarkerID, time: Double, note: String) { self.id = id; self.time = time; self.note = note }
    }

    /// The transcript in short timed lines ("[12.3–17.9] …"): a break at a pause, at the end of
    /// a sentence once a line has a few words, or after 30 words.
    public static func lines(_ words: [TimedWord]) -> [(start: Double, end: Double, text: String)] {
        var lines: [(start: Double, end: Double, text: String)] = []
        var current: [TimedWord] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            lines.append((first.start, last.end, current.map(\.text).joined(separator: " ")))
            current = []
        }
        for word in words {
            if let last = current.last {
                let sentenceEnd = last.text.last.map { ".?!".contains($0) } ?? false
                if word.start - last.end > 0.7 || (sentenceEnd && current.count >= 6) || current.count >= 30 { flush() }
            }
            current.append(word)
        }
        flush()
        return lines
    }

    /// What the AI is asked (the system part and the user part) for a plan.
    public struct Brief: Sendable {
        public var words: [TimedWord]
        public var markers: [PlanMarker]
        /// What the user asked for ("mostly full screen, about 8"), or "".
        public var guidance: String
        public var style: AnimationStyle
        public var duration: Double
        public var vertical: Bool

        public init(words: [TimedWord], markers: [PlanMarker] = [], guidance: String = "", style: AnimationStyle,
                    duration: Double, vertical: Bool) {
            self.words = words; self.markers = markers; self.guidance = guidance; self.style = style
            self.duration = duration; self.vertical = vertical
        }

        /// The placements this video's shape allows.
        public var placements: [AnimationPlacement] {
            let canvas = Canvas(width: vertical ? 1080 : 1920, height: vertical ? 1920 : 1080)
            return AnimationPlacement.allCases.filter { $0.fits(canvas) }
        }

        public var system: String {
            let shapes = placements.map { p -> String in
                switch p {
                case .over: "\"over\": drawn over the speaker, who stays visible; for a quick number, key word, short list or label"
                case .fullScreen: "\"full screen\": fills the frame, the speaker is hidden; for explanations where the picture carries it (maps, processes, comparisons, diagrams)"
                case .headshot: "\"headshot\": full screen with the speaker in a small circle in the corner; for longer explanations where their presence matters"
                case .speakerLeft, .speakerRight: "\"\(p.key)\": the speaker on one half of the frame, the animation on the other; for a list or chart that builds up while they talk"
                case .speakerTop, .speakerBottom: "\"\(p.key)\": the speaker on one half of the frame, the animation on the other; for a list or chart that builds up while they talk"
                }
            }.joined(separator: "\n- ")
            return """
                You plan animations for a \(vertical ? "vertical Short" : "YouTube video"), like a skilled \
                editor would: short animated graphics that illustrate what the speaker is saying at \
                that moment. You don't make them; an animator makes each one later from your request.

                How each one can be placed:
                - \(shapes)
                Mix them: a video that switches between animations over the speaker and full-screen \
                ones keeps viewers watching.

                Rules:
                - Each animation is \(Int(shortest))–\(Int(longest)) seconds and covers the words it \
                illustrates: start and end are times from the transcript lines (seconds), at word boundaries.
                - Animations never overlap, and leave the speaker on their own most of the time: \
                unless asked otherwise, about one animation per minute of video, with at least 10 \
                seconds between them.
                - Choose moments a picture explains better than words: numbers, lists, steps, \
                comparisons, places, timelines, key terms, before/after. Not greetings, asides or \
                calls to subscribe.
                - The request is all the animator gets besides the words spoken in that span and \
                the style, so make it concrete and self-contained: what to draw and how it builds \
                up, with the actual numbers, names and terms. One or two sentences.
                - stock: a few search words for real photos (e.g. "Prague castle") only when a photo \
                helps more than a drawing; otherwise "".
                - The user's markers come first: a marker whose note asks for an animation or \
                something visual becomes an animation at the marker's time (marker set to its id), \
                following its note (its placement words, what to show). Leave other markers \
                (music, cuts, titles) out. marker is "" for animations you suggest yourself.
                - What the user asks for below overrides these defaults (how many, which placements).
                """
        }

        public var user: String {
            var parts = [String(format: "The video is %.0f seconds long.", duration)]
            parts.append("The animations will be in the style \"\(style.name)\"\(style.notes.isEmpty ? "" : " (\(style.notes))").")
            let wanted = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
            if !wanted.isEmpty { parts.append("What I want: \(wanted)") }
            if !markers.isEmpty {
                parts.append("My markers:\n" + markers.map { String(format: "- id %@ at %.1f s: \"%@\"", $0.id.uuid.uuidString, $0.time, $0.note) }.joined(separator: "\n"))
            }
            parts.append("The transcript:\n" + AnimationPlan.lines(words).map { String(format: "[%.1f–%.1f] %@", $0.start, $0.end, $0.text) }.joined(separator: "\n"))
            return parts.joined(separator: "\n\n")
        }
    }

    /// The structured answer asked for.
    public static func schema(placements: [AnimationPlacement]) -> [String: Any] {
        ["type": "object",
         "properties": [
            "animations": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "start": ["type": "number"],
                        "end": ["type": "number"],
                        "placement": ["type": "string", "enum": placements.map(\.key)],
                        "request": ["type": "string"],
                        "stock": ["type": "string"],
                        "marker": ["type": "string"],
                    ],
                    "required": ["start", "end", "placement", "request", "stock", "marker"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
         ],
         "required": ["animations"],
         "additionalProperties": false]
    }

    /// Reads the answer: the suggested animations in time order, each at most `longest` long
    /// and at least `shortest`, inside the video, in a placement the video allows, without
    /// overlaps (the earlier one wins) and with each marker used once. Nil if it isn't the JSON asked for.
    public static func parse(_ text: String, brief: Brief) -> [Entry]? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let list = json["animations"] as? [[String: Any]] else { return nil }
        let allowed = brief.placements
        let markerIDs = Dictionary(brief.markers.map { ($0.id.uuid.uuidString.lowercased(), $0.id) }) { a, _ in a }
        var entries: [Entry] = list.compactMap { row in
            guard let start = (row["start"] as? NSNumber)?.doubleValue, let end = (row["end"] as? NSNumber)?.doubleValue,
                  let request = (row["request"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty else { return nil }
            let s = max(0, start), e = min(brief.duration, end, s + longest)
            guard e - s >= shortest - 0.01 else { return nil }
            var placement = (row["placement"] as? String).flatMap(AnimationPlacement.init(key:)) ?? .over
            if !allowed.contains(placement) {
                placement = allowed.first { $0 == placement.fitted(to: Canvas(width: brief.vertical ? 1080 : 1920, height: brief.vertical ? 1920 : 1080)) } ?? .over
            }
            let marker = (row["marker"] as? String).flatMap { markerIDs[$0.lowercased()] }
            return Entry(start: s, end: e, placement: placement, request: request,
                         stock: (row["stock"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", marker: marker)
        }
        entries.sort { $0.start < $1.start }
        var kept: [Entry] = []
        var usedMarkers = Set<MarkerID>()
        for var entry in entries {
            if let last = kept.last, entry.start < last.end - 0.1 { continue }
            if let m = entry.marker {
                if usedMarkers.contains(m) { entry.marker = nil } else { usedMarkers.insert(m) }
            }
            kept.append(entry)
        }
        return kept
    }

    /// Snaps each row to the words it covers (from the first word ending after its start to
    /// the last one starting before its end), keeping it at most `longest`; rows over no
    /// words are dropped.
    public static func snap(_ entries: [Entry], to words: [TimedWord]) -> [Entry] {
        entries.compactMap { entry in
            var covered = words.filter { $0.end > entry.start + 0.05 && $0.start < entry.end - 0.05 }
            while let first = covered.first, let last = covered.last, last.end - first.start > longest + 0.01, covered.count > 1 {
                covered.removeLast()
            }
            guard let first = covered.first, let last = covered.last else { return nil }
            var e = entry
            e.start = first.start; e.end = last.end
            e.from = first.id; e.to = last.id
            e.quote = covered.map(\.text).joined(separator: " ")
            return e
        }
    }

    /// What asking for the plan roughly costs in USD: the transcript in, a list and some
    /// thinking out.
    public static func cost(of brief: Brief, price: (input: Double, output: Double)) -> Double {
        let input = Double(brief.system.count + brief.user.count) / 3.5
        let output = 4_000.0 + 120 * max(4, brief.duration / 60)
        return (input * price.input + output * price.output) / 1_000_000
    }
}

/// Style from a picture (ANIM-002): the AI looks at a screenshot (an app, a website, a
/// thumbnail) and suggests a style from it, which fills in the style form to check and save.
public enum StyleFromPicture {
    public static let system = """
        You turn a picture of a brand (a screenshot of an app or website, a logo, a thumbnail) \
        into a style for animated graphics in videos. Pick:
        - colours: 2–4 colours as "#RRGGBB", most used first: the brand's main colour, an \
        accent, and the colours text sits on and is written in.
        - font: the installed font from the list given that's closest to the picture's lettering.
        - background: "#RRGGBB" for full-screen animations, the picture's main background \
        colour; or "" if it should be transparent.
        - motion: calm, snappy or playful, whichever suits the brand's feel.
        - notes: one or two short sentences on the look that colours can't say (shapes, corner \
        roundness, line weight, flat or with depth, icon style, capitals or not). No colour codes.
        - name: a short name for the style (two words at most), from the brand if it's shown.
        """

    /// The user part: the fonts installed on this Mac to choose from, and anything the user added.
    public static func user(fonts: [String], hint: String = "") -> String {
        var text = "Installed fonts: " + fonts.joined(separator: ", ")
        let hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hint.isEmpty { text += "\n\nAlso: \(hint)" }
        return text + "\n\nMake a style from this picture."
    }

    public static var schema: [String: Any] {
        ["type": "object",
         "properties": [
            "name": ["type": "string"],
            "colours": ["type": "array", "items": ["type": "string"]],
            "font": ["type": "string"],
            "background": ["type": "string"],
            "motion": ["type": "string", "enum": AnimationStyle.Motion.allCases.map(\.rawValue)],
            "notes": ["type": "string"],
         ],
         "required": ["name", "colours", "font", "background", "motion", "notes"],
         "additionalProperties": false]
    }

    /// "#RRGGBB" in capitals, from "#rrggbb", "rrggbb" or "#rgb"; nil if it isn't a colour.
    public static func hex(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespaces).uppercased()
        if t.hasPrefix("#") { t.removeFirst() }
        if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
        guard t.count == 6, t.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + t
    }

    /// Reads the answer into a style: colours that aren't colours are dropped (2–4 kept, else
    /// Clean's), a font not installed becomes the closest by name (else Clean's). Nil if it
    /// isn't the JSON asked for.
    public static func parse(_ text: String, fonts: [String]) -> AnimationStyle? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        var colours = (json["colours"] as? [String] ?? []).compactMap(hex)
        colours = Array(NSOrderedSet(array: colours).array as? [String] ?? colours).prefix(4).map { $0 }
        if colours.count < 2 { colours = AnimationStyle.clean.colours }
        let wanted = (json["font"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let font = fonts.first { $0.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? fonts.first { !wanted.isEmpty && ($0.lowercased().hasPrefix(wanted.lowercased()) || wanted.lowercased().hasPrefix($0.lowercased())) }
            ?? AnimationStyle.clean.font
        let name = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AnimationStyle(name: name.isEmpty ? "From picture" : String(name.prefix(30)),
                              colours: colours, font: font,
                              background: (json["background"] as? String).flatMap(hex),
                              motion: (json["motion"] as? String).flatMap(AnimationStyle.Motion.init(rawValue:)) ?? .snappy,
                              notes: (json["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
}
