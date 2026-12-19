import Foundation

// Captions drawn on the video (CAP-001–005, QUICK-004).
//
// A captions item covers a stretch of speech: its start and end are anchored to the first
// and last word, like any other item. The text isn't stored in the item: it's built from the
// transcript's kept words every time, so a corrected word or a cut shows up in the captions
// straight away (design doc §3.4). Only the look, the position and any translation belong to
// the item.

/// How captions look. A copy lives in each captions item; the built-in and saved styles are
/// starting points (CAP-004). Sizes are in output pixels on a 1080-pixel-high canvas.
public struct CaptionStyle: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Each cue appears whole.
        case `static`
        /// The word being spoken is highlighted (CAP-003).
        case wordByWord
    }

    public var name: String
    public var mode: Mode = .static
    /// The font family, e.g. "Manrope"; nil = the system font (SF Pro). A font that isn't
    /// installed on this Mac falls back to the system font.
    public var font: String? = nil
    /// Font size in pixels (at 1080p).
    public var size: Double = 50
    /// −0.8 (thin) … 0.62 (black); the same scale as Core Text's font weight trait.
    public var weight: Double = 0.3
    /// "#RRGGBB" colours.
    public var color: String = "#FFFFFF"
    /// Word-by-word: colour of the word being spoken.
    public var highlightColor: String = "#FFD60A"
    /// Word-by-word: a rounded box behind the word being spoken; nil = none.
    public var wordBoxColor: String? = nil
    /// Word-by-word: a line under the word being spoken (in its colour).
    public var wordUnderline: Bool = false
    /// Word-by-word: the word being spoken drawn a little bigger.
    public var wordGrow: Bool = false
    /// Outline around the letters, in pixels (0 = none).
    public var outlineWidth: Double = 0
    public var outlineColor: String = "#000000"
    /// A soft dark shadow under the letters.
    public var shadow: Bool = true
    /// A box behind the text; nil = no box.
    public var boxColor: String? = nil
    public var boxOpacity: Double = 0.7
    public var uppercase: Bool = false
    /// A cue is closed when it reaches this many characters (two lines of ~42 by default;
    /// short punchy styles use fewer).
    public var maxCharacters: Int = 84
    /// Lines wrap at this fraction of the canvas width: the width of the captions' box, centred
    /// on the item's x (dragged on the preview, or the inspector's Box width).
    public var maxWidth: Double = 0.8

    public init(name: String) { self.name = name }

    /// Reads a style; anything missing (e.g. a setting added after the project was saved)
    /// keeps its default, so older projects and saved styles still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle(name: "")
        name = try c.decode(String.self, forKey: .name)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? d.mode
        font = try c.decodeIfPresent(String.self, forKey: .font)
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        weight = try c.decodeIfPresent(Double.self, forKey: .weight) ?? d.weight
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        highlightColor = try c.decodeIfPresent(String.self, forKey: .highlightColor) ?? d.highlightColor
        wordBoxColor = try c.decodeIfPresent(String.self, forKey: .wordBoxColor)
        wordUnderline = try c.decodeIfPresent(Bool.self, forKey: .wordUnderline) ?? d.wordUnderline
        wordGrow = try c.decodeIfPresent(Bool.self, forKey: .wordGrow) ?? d.wordGrow
        outlineWidth = try c.decodeIfPresent(Double.self, forKey: .outlineWidth) ?? d.outlineWidth
        outlineColor = try c.decodeIfPresent(String.self, forKey: .outlineColor) ?? d.outlineColor
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
        boxColor = try c.decodeIfPresent(String.self, forKey: .boxColor)
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? d.boxOpacity
        uppercase = try c.decodeIfPresent(Bool.self, forKey: .uppercase) ?? d.uppercase
        maxCharacters = try c.decodeIfPresent(Int.self, forKey: .maxCharacters) ?? d.maxCharacters
        maxWidth = try c.decodeIfPresent(Double.self, forKey: .maxWidth) ?? d.maxWidth
    }

    // MARK: Built-in styles

    /// White text with a soft shadow, two lines at the bottom: the default.
    public static let clean = CaptionStyle(name: "Clean white")

    /// White text on a dark box: readable over anything.
    public static let boxed: CaptionStyle = {
        var s = CaptionStyle(name: "Boxed")
        s.size = 44; s.shadow = false; s.boxColor = "#000000"; s.boxOpacity = 0.72
        return s
    }()

    /// Big, bold, outlined, a few words at a time, word by word: the Shorts look.
    public static let bold: CaptionStyle = {
        var s = CaptionStyle(name: "Bold pop")
        s.mode = .wordByWord; s.size = 74; s.weight = 0.62; s.outlineWidth = 6
        s.uppercase = true; s.maxCharacters = 22; s.maxWidth = 0.7
        return s
    }()

    /// Smaller text on a light box, like TV subtitles: used for translations.
    public static let subtitle: CaptionStyle = {
        var s = CaptionStyle(name: "Subtitle")
        s.size = 40; s.shadow = false; s.boxColor = "#000000"; s.boxOpacity = 0.55
        return s
    }()

    /// Translated subtitles big enough for a phone: for Shorts.
    public static let shortsSubtitle: CaptionStyle = {
        var s = CaptionStyle(name: "Shorts subtitle")
        s.size = 54; s.weight = 0.5; s.shadow = false; s.boxColor = "#000000"; s.boxOpacity = 0.6
        s.maxCharacters = 34; s.maxWidth = 0.85
        return s
    }()

    public static let builtIn: [CaptionStyle] = [.clean, .boxed, .bold, .subtitle, .shortsSubtitle]

    /// How narrow or wide the box the lines wrap in can be (fraction of the frame's width).
    public static let widths: ClosedRange<Double> = 0.15...1
}

/// What a captions item shows (ItemContent.captions).
public struct Captions: Codable, Sendable, Hashable {
    public var style: CaptionStyle
    /// nil: the words as spoken. A language: translated into it (CAP-005). Sentences already
    /// spoken in that language are shown as spoken.
    public var translateTo: Language?
    /// Translations, keyed by the sentence as it's heard (kept words, corrected text). A
    /// sentence whose words change (a correction, a cut inside it) no longer matches and
    /// needs translating again; the others keep theirs.
    public var translations: [String: String] = [:]
    /// false: only written to the subtitle file on export, not drawn on the video (e.g. an
    /// English track for the whole video that YouTube viewers can switch on).
    public var onVideo: Bool = true
    /// nil: the scenes' own words. A sound layer (e.g. "Voiceover"): the words heard from the
    /// sounds on it instead, for a video whose speech comes from a voiceover.
    public var layer: LayerID?

    public init(style: CaptionStyle = .clean, translateTo: Language? = nil) {
        self.style = style; self.translateTo = translateTo
    }

    /// Default positions (x is the centre, y the bottom of the text). Translated subtitles sit
    /// low, near the bottom edge; captions sit above them, so both can show at once without
    /// overlapping (both are often used together).
    public static let captionsTransform = Transform(x: 0.5, y: 0.80)
    public static let subtitlesTransform = Transform(x: 0.5, y: 0.955)
    public var defaultTransform: Transform { translateTo == nil ? Self.captionsTransform : Self.subtitlesTransform }

    /// On a vertical Short, YouTube covers the bottom fifth (title, description, buttons) and
    /// the right edge (like, comment…): captions sit higher, about two thirds of the way down,
    /// with translated subtitles just below them.
    public static let shortsCaptionsTransform = Transform(x: 0.5, y: 0.64)
    public static let shortsSubtitlesTransform = Transform(x: 0.5, y: 0.73)

    /// Where new captions go on a frame of this shape.
    public func defaultTransform(on canvas: Canvas) -> Transform {
        guard canvas.height > canvas.width else { return defaultTransform }
        return translateTo == nil ? Self.shortsCaptionsTransform : Self.shortsSubtitlesTransform
    }
}

/// One caption on screen.
public struct CaptionCue: Sendable, Hashable {
    public struct CueWord: Sendable, Hashable {
        public var text: String
        public var time: TimeRange
    }
    /// Timeline time.
    public var time: TimeRange
    public var text: String
    /// The spoken words with their times, for the word-by-word highlight. Empty for
    /// translated text, which has no word timing.
    public var words: [CueWord]
    /// Index into `words` of the word being spoken at `t`, if any.
    public func word(at t: Double) -> Int? {
        words.lastIndex { $0.time.start <= t }
    }
}

/// A sentence of a captions item, as heard: what gets translated.
public struct CaptionSentence: Sendable, Hashable {
    public var text: String
    public var language: Language
    public init(text: String, language: Language) { self.text = text; self.language = language }
}

public enum CaptionCues {
    /// Kept words inside a captions item, in play order, with their timeline times.
    static func words(_ item: Item, resolved: ResolvedVideo, project: Project) -> [(time: TimeRange, word: Word)] {
        guard let range = resolved.itemTimes[item.id] else { return [] }
        var out: [(TimeRange, Word)] = []
        // Captions of a voiceover: the words heard from the sounds on its layer.
        if case .captions(let c) = item.content, let layer = c.layer {
            var seen: Set<WordID> = []
            for lw in resolved.layerWords(layer, project: project) {
                let mid = (lw.time.start + lw.time.end) / 2
                guard mid >= range.start - 0.001, mid <= range.end + 0.001, seen.insert(lw.word.id).inserted else { continue }
                out.append((lw.time, lw.word))
            }
            return out
        }
        // Kept words are in play order, so find the first one in range with a binary search.
        let kept = resolved.keptWords
        func mid(_ i: Int) -> Double { resolved.wordTimes[kept[i]].map { ($0.start + $0.end) / 2 } ?? 0 }
        var lo = 0, hi = kept.count
        while lo < hi {
            let m = (lo + hi) / 2
            if mid(m) < range.start - 0.001 { lo = m + 1 } else { hi = m }
        }
        for id in kept[lo...] {
            guard let t = resolved.wordTimes[id] else { continue }
            guard (t.start + t.end) / 2 <= range.end + 0.001 else { break }
            if let w = resolved.transcriptWord(id) { out.append((t, w)) }
        }
        return out
    }

    /// The item's kept words split into sentences (at sentence ends).
    static func sentences(_ words: [(time: TimeRange, word: Word)]) -> [[(time: TimeRange, word: Word)]] {
        var out: [[(time: TimeRange, word: Word)]] = [], current: [(time: TimeRange, word: Word)] = []
        for w in words {
            current.append(w)
            if w.word.sentenceEnd { out.append(current); current = [] }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// A sentence's language is its most common language (on a tie, its first word's).
    static func language(_ words: [(time: TimeRange, word: Word)]) -> Language {
        var counts: [Language: Int] = [:]
        for w in words { counts[w.word.language, default: 0] += 1 }
        let first = words.first?.word.language ?? .en
        let most = counts.values.max() ?? 0
        return counts[first] == most ? first : counts.first { $0.value == most }?.key ?? first
    }

    static func text(_ words: [(time: TimeRange, word: Word)]) -> String {
        words.map(\.word.text).joined(separator: " ")
    }

    /// The sentences to translate (all of them, translated or not), in order.
    public static func sentences(item: Item, resolved: ResolvedVideo, project: Project) -> [CaptionSentence] {
        sentences(words(item, resolved: resolved, project: project)).map { s in
            CaptionSentence(text: text(s), language: language(s))
        }
    }

    /// The sentence of a captions item playing at timeline time `t` (or the last one before
    /// it), with its time and current translation, for editing a subtitle by hand.
    public static func sentence(at t: Double, item: Item, captions: Captions, resolved: ResolvedVideo,
                                project: Project) -> (sentence: CaptionSentence, time: TimeRange, translation: String?)? {
        let all = sentences(words(item, resolved: resolved, project: project))
        guard let s = all.last(where: { $0.first!.time.start <= t + 0.001 }) ?? all.first else { return nil }
        let sentence = CaptionSentence(text: text(s), language: language(s))
        return (sentence, TimeRange(s.first!.time.start, s.last!.time.end), captions.translations[sentence.text])
    }

    /// Start times of every sentence of a captions item (to step from one to the next).
    public static func sentenceStarts(item: Item, resolved: ResolvedVideo, project: Project) -> [Double] {
        sentences(words(item, resolved: resolved, project: project)).map { $0.first!.time.start }
    }

    /// Sentences that still need translating (none if the item isn't translated).
    public static func untranslated(item: Item, captions: Captions, resolved: ResolvedVideo, project: Project) -> [CaptionSentence] {
        guard let target = captions.translateTo else { return [] }
        return sentences(item: item, resolved: resolved, project: project)
            .filter { $0.language != target && captions.translations[$0.text] == nil }
    }

    /// The cues of a captions item, in timeline order.
    public static func cues(item: Item, captions: Captions, resolved: ResolvedVideo, project: Project) -> [CaptionCue] {
        let style = captions.style
        let all = words(item, resolved: resolved, project: project)
        var cues: [CaptionCue] = []
        for sentence in sentences(all) {
            let spoken = text(sentence)
            let language = Self.language(sentence)
            let groups = Subtitles.groups(sentence.map { ($0.time, $0.word.text) }, maxCharacters: style.maxCharacters)
            if captions.translateTo != nil {
                // Translated: the translation is split into as many pieces as the spoken
                // sentence has cues, and each piece is shown while its spoken part plays.
                // Untranslated sentences show the spoken words until they're translated.
                // (A sentence heard as already in the target language has a translation only
                // if the user typed one, e.g. Czech the transcriber mistook for English.)
                if let translated = captions.translations[spoken] {
                    let pieces = split(translated, into: groups.count, maxCharacters: style.maxCharacters)
                    for (group, piece) in zip(groups, pieces) {
                        let ws = group.map { sentence[$0] }
                        cues.append(CaptionCue(time: TimeRange(ws.first!.time.start, ws.last!.time.end),
                                               text: piece, words: []))
                    }
                    continue
                }
            }
            for group in groups {
                let ws = group.map { sentence[$0] }
                cues.append(CaptionCue(time: TimeRange(ws.first!.time.start, ws.last!.time.end),
                                       text: text(ws),
                                       words: ws.map { .init(text: $0.word.text, time: $0.time) }))
            }
        }
        // Each cue stays up until the next one starts if the gap is short (no flicker
        // between cues), and at least `Subtitles.minDuration` where there's room.
        for i in cues.indices {
            let next = i + 1 < cues.count ? cues[i + 1].time.start : .infinity
            if next - cues[i].time.end < 0.5 { cues[i].time.end = max(cues[i].time.end, min(next, cues[i].time.end + 0.5)) }
            if cues[i].time.duration < Subtitles.minDuration {
                cues[i].time.end = min(cues[i].time.start + Subtitles.minDuration, next)
            }
        }
        return cues
    }

    /// The cue showing at a timeline time.
    public static func cue(at t: Double, in cues: [CaptionCue]) -> CaptionCue? {
        cues.last { $0.time.start <= t && t < $0.time.end }
    }

    /// Splits text into `count` pieces at spaces, with about the same number of characters
    /// each (more pieces if a piece would be longer than `maxCharacters`, merged at the end).
    static func split(_ text: String, into count: Int, maxCharacters: Int) -> [String] {
        let words = text.split(separator: " ").map(String.init)
        guard count > 1, words.count > 1 else { return [text] + Array(repeating: "", count: max(0, count - 1)) }
        let n = min(count, words.count)
        let total = text.count
        var pieces: [String] = [], current: [String] = []
        var used = 0
        for (i, w) in words.enumerated() {
            current.append(w)
            used += w.count + 1
            let remainingWords = words.count - i - 1
            let remainingPieces = n - pieces.count - 1
            // Close the piece when it has its share of the characters, keeping at least one
            // word for each piece still to come.
            if remainingPieces > 0, remainingWords >= remainingPieces,
               Double(used) >= Double(total) * Double(pieces.count + 1) / Double(n) || remainingWords == remainingPieces {
                pieces.append(current.joined(separator: " ")); current = []
            }
        }
        if !current.isEmpty { pieces.append(current.joined(separator: " ")) }
        // Keep one piece per spoken cue (empty pieces just don't show anything).
        while pieces.count < count { pieces.append("") }
        return pieces
    }
}

// MARK: - Subtitle files

extension Subtitles {
    /// One subtitle file per language the video has translated subtitles in (`<name>.en.srt`,
    /// `<name>.cs.srt`, CAP-006), as SRT text. Languages with no subtitles are left out.
    public static func translatedFiles(project: Project, video: Video) -> [Language: String] {
        var files: [Language: String] = [:]
        var languages = Set<Language>()
        for layer in video.layers {
            for item in layer.items { if case .captions(let c) = item.content, let l = c.translateTo { languages.insert(l) } }
        }
        for language in languages {
            let cues = translatedCues(project: project, video: video, language: language)
            if !cues.isEmpty { files[language] = srt(cues) }
        }
        return files
    }

    /// The cues of every translated captions item into `language` (for `<name>.en.srt`).
    public static func translatedCues(project: Project, video: Video, language: Language) -> [Cue] {
        let resolved = ResolvedVideo(project: project, video: video)
        var out: [Cue] = []
        for layer in video.layers {
            for item in layer.items {
                guard case .captions(let c) = item.content, c.translateTo == language else { continue }
                // Files use the normal subtitle length, whatever the on-screen style.
                var plain = c
                plain.style.maxCharacters = maxCharacters
                out += CaptionCues.cues(item: item, captions: plain, resolved: resolved, project: project)
                    .filter { !$0.text.isEmpty }
                    .map { Cue(time: $0.time, text: $0.text) }
            }
        }
        return out.sorted { $0.time.start < $1.time.start }
    }
}

// MARK: - Adding captions

extension Project {
    /// Adds a captions item over the words `from`…`through` (play order). It goes on the
    /// front-most captions layer that's free at that time, or a new captions layer at the front.
    mutating func addCaptions(_ videoID: VideoID, from: WordID, through: WordID, captions: Captions) throws {
        guard let v = videos.firstIndex(where: { $0.id == videoID }) else { throw EditError.unknownVideo }
        let resolved = ResolvedVideo(project: self, video: videos[v])
        guard let a = resolved.keptWords.firstIndex(of: from),
              let b = resolved.keptWords.firstIndex(of: through) else { throw EditError.unknownWord }
        let first = resolved.keptWords[min(a, b)], last = resolved.keptWords[max(a, b)]
        let range = TimeRange(resolved.wordTimes[first]!.start, resolved.wordTimes[last]!.end)
        let item = Item(start: .word(first, edge: .start, offset: 0), end: .word(last, edge: .end, offset: 0),
                        content: .captions(captions), transform: captions.defaultTransform(on: videos[v].canvas))
        placeCaptions(item, in: v, range: range, resolved: resolved)
    }

    /// Adds a captions item showing the words of a voiceover layer (`captions.layer`) heard
    /// between timeline times `range`. Its ends are attached to the scenes' speech at those
    /// times, like the voiceover's own sounds, so it moves with them when earlier parts are cut.
    mutating func addLayerCaptions(_ videoID: VideoID, range: TimeRange, captions: Captions) throws {
        guard let v = videos.firstIndex(where: { $0.id == videoID }) else { throw EditError.unknownVideo }
        guard let layer = captions.layer, videos[v].layer(layer) != nil else { throw EditError.unknownLayer }
        guard range.duration > 0 else { throw EditError.outsideVideo }
        let resolved = ResolvedVideo(project: self, video: videos[v])
        let item = Item(start: resolved.anchor(at: range.start), end: resolved.anchor(at: range.end),
                        content: .captions(captions), transform: captions.defaultTransform(on: videos[v].canvas))
        placeCaptions(item, in: v, range: range, resolved: resolved)
    }

    /// Puts a new captions item on the front-most captions layer that's free over `range`, or
    /// on a new captions layer at the front.
    private mutating func placeCaptions(_ item: Item, in v: Int, range: TimeRange, resolved: ResolvedVideo) {
        guard case .captions(let captions) = item.content else { return }
        if let free = resolved.freeLayer(.caption, during: range), let l = videos[v].layers.firstIndex(where: { $0.id == free }) {
            videos[v].layers[l].items.append(item)
        } else {
            let name = captions.translateTo.map { "\($0.name) subtitles" } ?? "Captions"
            videos[v].layers.append(Layer(name: name, kind: .caption, items: [item]))
        }
    }
}


