import Foundation

// The project model (design doc §3). Everything is a plain value type (struct/enum), so:
// - copying a Project is cheap (Swift arrays are copy-on-write), which makes snapshot undo easy;
// - the whole thing turns into JSON with Codable for saving and for sending to the LLM.
//
// Times are in seconds (Double). "Source time" means a position inside a media file;
// "timeline time" means a position in the edited video. The resolver converts between them.

/// A start/end pair in seconds. `end` is exclusive.
public struct TimeRange: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    public var duration: Double { end - start }
    public func contains(_ t: Double) -> Bool { t >= start && t < end }
    public func overlaps(_ other: TimeRange) -> Bool { start < other.end && other.start < end }
}

// MARK: - Project and shared data

public struct Project: Codable, Sendable {
    /// Bumped whenever the JSON shape changes, so old files can be migrated (design doc §10).
    /// 2: scenes (`Segment.startsScene`, `Segment.transition`).
    public static let currentSchemaVersion = 2

    public var schemaVersion = Project.currentSchemaVersion
    public var id = ProjectID()
    public var name: String
    public var sources: [SourceMedia] = []
    /// One transcript per source that has speech. Shared by every video in the project, so a
    /// correction made once shows up in the long-form and every Short (PROJ-002).
    public var transcripts: [Transcript] = []
    /// The long-form video plus any Shorts (PROJ-001). V1 uses just the first one.
    public var videos: [Video] = []
    /// The animation style this project's AI animations use (ANIM-002), by name; nil = the
    /// default style from Settings. (Older project files don't have it: nil.)
    public var animationStyle: String?

    public init(name: String) { self.name = name }

    public func source(_ id: SourceID) -> SourceMedia? { sources.first { $0.id == id } }
    public func transcript(for source: SourceID) -> Transcript? { transcripts.first { $0.source == source } }
    public func video(_ id: VideoID) -> Video? { videos.first { $0.id == id } }

    /// Finds a word anywhere in the project, with the source it belongs to.
    public func word(_ id: WordID) -> (word: Word, source: SourceID)? {
        for t in transcripts {
            if let w = t.words.first(where: { $0.id == id }) { return (w, t.source) }
        }
        return nil
    }
}

/// A media file used by the project (a recording, screen capture, clip…).
public struct SourceMedia: Codable, Sendable, Identifiable, Hashable {
    public var id = SourceID()
    public var name: String                 // file name shown in the UI, e.g. "intro-talking-head.mov"
    public var location: MediaLocation
    public var kind: SourceKind
    public var duration: Double
    public var fps: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var proxy: ProxyState = .notNeeded
    /// Voice clean-up for this recording's sound (AUD-002/003), wherever it's used as a scene.
    public var voice: VoiceCleanup?
    /// "Fix sync": how many seconds late this recording's picture is compared with its sound
    /// (an iPhone used as a camera sends its pictures a few hundred milliseconds late). The
    /// picture is played that much earlier so lips match the words; the sound, and so the
    /// transcript and every cut, stay where they are. nil = in sync. The file isn't changed.
    public var pictureDelay: Double?
    /// For an image found with image search (OVL-009): who made it, its licence and where it
    /// came from, so it can be credited in the description (TXT-008). nil for your own files.
    public var credit: ImageCredit?

    public init(name: String, location: MediaLocation, kind: SourceKind, duration: Double,
                fps: Double, pixelWidth: Int, pixelHeight: Int) {
        self.name = name; self.location = location; self.kind = kind; self.duration = duration
        self.fps = fps; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
    }

    /// The project's one blank "recording" (an hour of black silence), for inserted scenes.
    public static func blank() -> SourceMedia {
        SourceMedia(name: "Blank", location: .collected(relativePath: ""), kind: .blank,
                    duration: 3600, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    }
    public var isBlank: Bool { kind == .blank }
    /// Filmed upright (e.g. an iPhone held in portrait): taller than wide as it's shown.
    public var isPortrait: Bool { kind != .audio && !isBlank && pixelHeight > pixelWidth }
    /// A still image has no length; it's treated as an hour long, so it can be shown for
    /// as long as needed.
    public static let stillDuration: Double = 3600
}

/// How a recording's voice is cleaned up (AUD-002 Voice Clean-up, AUD-003 compressor). The app
/// makes a cleaned copy of the recording's sound once, in the background, and plays and
/// exports that copy in its place.
public struct VoiceCleanup: Codable, Sendable, Hashable {
    /// Voice Clean-up: removes background noise and room echo, keeping the voice. How much of
    /// the cleaned sound is used, 0…1 (0 = off). Below 1 some of the original is mixed back
    /// in, which can sound more natural.
    public var noiseRemoval: Double
    /// Compressor: evens out quiet and loud words.
    public var compress: Bool
    /// Leveller: lifts quiet speech (another voice on a phone speaker, someone further from the
    /// microphone) up to the main voice, word by word, using the transcript (`Leveller`).
    public var lift: Bool

    public init(noiseRemoval: Double = 0, compress: Bool = false, lift: Bool = false) {
        self.noiseRemoval = noiseRemoval; self.compress = compress; self.lift = lift
    }

    // (Written by hand so projects saved before `lift` existed still open: missing = off.)
    // "studioSound" is the key older project files use, kept so they still open.
    private enum CodingKeys: String, CodingKey { case noiseRemoval = "studioSound", compress, lift }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        noiseRemoval = try c.decode(Double.self, forKey: .noiseRemoval)
        compress = try c.decode(Bool.self, forKey: .compress)
        lift = try c.decodeIfPresent(Bool.self, forKey: .lift) ?? false
    }

    /// Voice Clean-up's usual strength when switched on.
    public static let defaultStrength = 0.9

    /// Whether anything is switched on.
    public var isOn: Bool { noiseRemoval > 0.001 || compress || lift }

    /// Names the cleaned copy, so each combination of settings has its own file, e.g. "s90-c-l".
    public var cacheKey: String {
        "s\(Int((max(0, min(1, noiseRemoval)) * 100).rounded()))" + (compress ? "-c" : "") + (lift ? "-l" : "")
    }
}

public enum SourceKind: String, Codable, Sendable {
    case camera, screen, audio, image, clip
    /// No file: plays as black silence. Used for inserted blank scenes (EDIT-008), which get
    /// filled with titles, images or a recording later.
    case blank
}

/// Where the file lives (PROJ-005, design doc §3.6).
public enum MediaLocation: Codable, Sendable, Hashable {
    /// Imported files stay where they are. The bookmark lets us find them again after a move
    /// or when an external drive comes back.
    case referenced(path: String, bookmark: Data?)
    /// Copied into <project>/media/ by "Collect media".
    case collected(relativePath: String)
    /// Recorded in the app into <project>/recordings/.
    case recorded(relativePath: String)
}

public enum ProxyState: Codable, Sendable, Hashable {
    case notNeeded
    case building(progress: Double)
    case ready
}

/// A spoken language, by its ISO 639-1 code ("en", "cs", "de"). Any language works; the
/// ones a user speaks are set in Settings (the app's `SpokenLanguages`). Saved in the project
/// as the bare code, so projects from when only "en" and "cs" existed open as before.
public struct Language: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String
    /// "en-US", "EN" and "en" are all English.
    public init(rawValue: String) {
        let base = rawValue.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? rawValue
        self.rawValue = base.lowercased()
    }

    public static let en = Language(rawValue: "en")
    public static let cs = Language(rawValue: "cs")

    public var tag: String { rawValue.uppercased() }   // "EN" / "CS" in the UI

    /// "English", "Czech", "German" (in English), or the code when it isn't a language.
    public var name: String {
        if rawValue == "zh" { return "Chinese (Mandarin)" }
        return Locale(identifier: "en").localizedString(forLanguageCode: rawValue) ?? tag
    }

    /// True for a real ISO 639 language code (not "xx").
    public var isKnown: Bool {
        !rawValue.isEmpty && Locale(identifier: "en").localizedString(forLanguageCode: rawValue) != nil
            && Locale.LanguageCode(rawValue).isISOLanguage
    }

    /// The most widely spoken languages (English, Mandarin, Hindi, Spanish, French): offered
    /// for subtitles after the user's own languages.
    public static let mostSpoken: [Language] = ["en", "zh", "hi", "es", "fr"].map(Language.init(rawValue:))

    /// Every language with a two-letter code, by name (the "Other language" menus).
    public static var all: [Language] {
        Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 }
            .map(Language.init(rawValue:)).filter(\.isKnown).sorted { $0.name < $1.name }
    }

    /// The languages in `list` in the order given, each once.
    public static func unique(_ list: [Language]) -> [Language] {
        var seen = Set<Language>()
        return list.filter { seen.insert($0).inserted }
    }
}

public struct Transcript: Codable, Sendable {
    public var source: SourceID
    /// In source order.
    public var words: [Word]
    /// Stretches where the audio is quiet (source time, in order), found from the loudness
    /// at transcription time (`WordTiming.pauses`). The pause tools only ever remove time
    /// inside these, so they can't cut anything audible (EDIT-005).
    public var pauses: [TimeRange]

    public init(source: SourceID, words: [Word], pauses: [TimeRange] = []) {
        self.source = source; self.words = words; self.pauses = pauses
    }

    /// Indices of the words whose midpoint is inside `range` (a piece of the recording): the
    /// words that piece keeps. Words are in time order, so a binary search finds the first one.
    public func indices(midpointIn range: TimeRange) -> Range<Int> {
        func mid(_ i: Int) -> Double { (words[i].range.start + words[i].range.end) / 2 }
        var lo = 0, hi = words.count
        while lo < hi {
            let m = (lo + hi) / 2
            if mid(m) < range.start { lo = m + 1 } else { hi = m }
        }
        var end = lo
        while end < words.count && range.contains(mid(end)) { end += 1 }
        return lo..<end
    }

    // Projects saved before pauses existed have no "pauses" key.
    private enum CodingKeys: String, CodingKey { case source, words, pauses }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(SourceID.self, forKey: .source)
        words = try c.decode([Word].self, forKey: .words)
        pauses = try c.decodeIfPresent([TimeRange].self, forKey: .pauses) ?? []
    }
}

/// One transcribed word. Its ID never changes, which is what lets titles, captions and
/// screen shares stay attached to speech (design doc §3.3).
public struct Word: Codable, Sendable, Identifiable, Hashable {
    public var id = WordID()
    public var text: String                  // corrected text (TXT-006)
    public var originalText: String          // what the transcriber heard
    public var range: TimeRange              // in source time
    /// Detected per stretch, so two languages can mix in one video (brief §2).
    public var language: Language
    /// Last word of a sentence ("…has it.") — used for "until end of sentence" (OVL-010).
    public var sentenceEnd: Bool
    /// First word of a new paragraph in the transcript view.
    public var paragraphStart: Bool

    public init(text: String, range: TimeRange, language: Language,
                sentenceEnd: Bool = false, paragraphStart: Bool = false) {
        self.text = text; self.originalText = text; self.range = range; self.language = language
        self.sentenceEnd = sentenceEnd; self.paragraphStart = paragraphStart
    }
}

// MARK: - Per-video edits (PROJ-003: each video's edits are independent)

public struct Canvas: Codable, Sendable, Hashable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public static let landscape = Canvas(width: 1920, height: 1080)
    public static let portrait = Canvas(width: 1080, height: 1920)
    /// Taller than wide: a vertical video (a Short).
    public var isVertical: Bool { height > width }
}

public enum VideoKind: String, Codable, Sendable { case longForm, short }

public struct Video: Codable, Sendable, Identifiable, Hashable {
    public var id = VideoID()
    public var name: String
    public var kind: VideoKind
    public var canvas: Canvas
    /// The main recordings, in play order. Text-based editing = editing this list.
    public var spine: [Segment] = []
    /// Overlays above the spine. ARRAY ORDER = STACKING ORDER: first is at the back,
    /// last is at the front (QUICK-010). The timeline draws them reversed (front on top).
    public var layers: [Layer] = []
    /// A vertical video's crop follows the speaker's face (SHORT-004). nil = yes for Shorts.
    public var followFace: Bool?
    public var followsFace: Bool { followFace ?? (kind == .short) }
    /// Where the transcript's words come from: nil = the scenes' own sound (the recordings);
    /// a layer = the sounds on it, e.g. a "Voiceover" layer over footage whose sound is muted.
    /// Deleting words then cuts that layer's sounds, never the scenes (TranscriptLayer.swift).
    public var transcriptLayer: LayerID?
    /// What shows around a picture that doesn't fill the frame (a phone's screen); nil = black.
    public var background: SceneBackground?
    /// Markers with instructions (FLOW-002); read and change them through `markers`.
    var markerList: [Marker]?

    /// Turns the video into a vertical Short (9:16, 1080×1920) or a landscape video (16:9,
    /// 1920×1080). The footage fills the new frame; positions of titles and overlays are kept
    /// as fractions of the frame, so they stay roughly where they were.
    public mutating func setVertical(_ vertical: Bool) {
        canvas = vertical ? .portrait : .landscape
        kind = vertical ? .short : .longForm
    }

    public init(name: String, kind: VideoKind = .longForm, canvas: Canvas = .landscape) {
        self.name = name; self.kind = kind; self.canvas = canvas
    }

    public func layer(_ id: LayerID) -> Layer? { layers.first { $0.id == id } }

    /// Finds an item and the layer that holds it.
    public func item(_ id: ItemID) -> (item: Item, layer: Layer)? {
        for l in layers { if let i = l.items.first(where: { $0.id == id }) { return (i, l) } }
        return nil
    }
}

/// A kept stretch of one source.
public struct Segment: Codable, Sendable, Identifiable, Hashable {
    public var id = SegmentID()
    public var source: SourceID
    public var range: TimeRange              // in source time
    public var zoom: Zoom?                   // QUICK-006
    public var blur: Blur?                   // FX-001
    /// Set by S (EDIT-007): this piece begins a new scene, shown with a gap on the timeline.
    /// A change of recording begins a new scene too (see `Video.startsScene`), unless the
    /// scenes were joined (`joinsScene`). Setting a split clears that join.
    public var startsScene: Bool = false { didSet { if startsScene { joinsScene = false } } }
    /// Join Scenes across a change of recording: this piece carries on the previous scene
    /// even though it's from a different take (no gap, no transition, one set of settings).
    public var joinsScene: Bool = false
    /// How the previous scene changes into this one (OVL-003). Only used when this piece
    /// begins a scene; nil = a straight cut.
    public var transition: Transition?
    /// Sound levels go up to 200% (louder than recorded, e.g. a quiet take).
    public static let maxVolume = 2.0
    /// The recording's sound level, 0…2 (nil = 100%). Set for a whole scene at once from the
    /// scene inspector, so every piece of the scene carries it.
    public var volume: Double?
    /// A slow zoom or pan across the whole scene (FX-004). Every piece of the scene carries
    /// it; the movement runs from the scene's start to its end.
    public var kenBurns: KenBurns?
    /// In a Short (SHORT-004): where the vertical crop sits for this scene, set by hand, as the
    /// point of the recording's picture kept in the middle (0 = left edge, 1 = right edge).
    /// nil = follow the speaker's face (or the centre). Every piece of the scene carries it.
    public var cropX: Double?
    /// A copy of footage that also plays elsewhere in the video, e.g. a "coming up" teaser at
    /// the start or a pasted scene. Its words belong to the original: the transcript, captions
    /// and word anchors keep pointing there. (If the original is cut, the copy takes the words.)
    public var isRepeat: Bool?
    /// Colour adjustment (FX-002); nil = none. Every piece of the scene carries it.
    public var color: ColorAdjust?
    /// Playback speed (2 = twice as fast, 0.5 = slow motion); nil = normal. The sound keeps
    /// its pitch. Set over a stretch of the timeline, so it can cover part of a scene.
    public var speed: Double?
    /// A freeze frame: this piece shows one frame of the recording (at `range.start`, `range`
    /// is one frame long) for this many seconds, silent. nil = an ordinary piece.
    public var hold: Double?

    /// Speeds offered in menus and allowed by the operation.
    public static let speedLimits = 0.25...4.0

    /// Seconds of the recording played per second of the video: 2 at double speed, tiny for a
    /// freeze frame.
    public var rate: Double {
        if let hold, hold > 0 { return range.duration / hold }
        return speed ?? 1
    }
    /// How long this piece lasts in the edited video (its range is in recording time).
    public var length: Double { hold ?? range.duration / rate }

    /// What's left of this piece after a cut in it: a separate piece now (a new ID) that
    /// continues the same scene, so it doesn't start a scene or have a transition into it.
    /// The caller sets its range.
    func continuation() -> Segment {
        var rest = self
        rest.id = SegmentID()
        rest.startsScene = false
        rest.joinsScene = false
        rest.transition = nil
        return rest
    }

    public init(source: SourceID, range: TimeRange, zoom: Zoom? = nil, blur: Blur? = nil) {
        self.source = source; self.range = range; self.zoom = zoom; self.blur = blur
    }

    /// Same settings, so the two pieces of a split look identical.
    func sameLook(as other: Segment) -> Bool {
        zoom == other.zoom && blur == other.blur && volume == other.volume && kenBurns == other.kenBurns
            && isRepeat == other.isRepeat && cropX == other.cropX && color == other.color
            && speed == other.speed && hold == nil && other.hold == nil
    }

    // Older projects don't have the newer keys, so those are all optional when reading.
    private enum CodingKeys: String, CodingKey { case id, source, range, zoom, blur, startsScene, joinsScene, transition, volume, kenBurns, cropX, isRepeat, color, speed, hold }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(SegmentID.self, forKey: .id)
        source = try c.decode(SourceID.self, forKey: .source)
        range = try c.decode(TimeRange.self, forKey: .range)
        zoom = try c.decodeIfPresent(Zoom.self, forKey: .zoom)
        blur = try c.decodeIfPresent(Blur.self, forKey: .blur)
        startsScene = try c.decodeIfPresent(Bool.self, forKey: .startsScene) ?? false
        joinsScene = try c.decodeIfPresent(Bool.self, forKey: .joinsScene) ?? false
        transition = try c.decodeIfPresent(Transition.self, forKey: .transition)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        kenBurns = try c.decodeIfPresent(KenBurns.self, forKey: .kenBurns)
        cropX = try c.decodeIfPresent(Double.self, forKey: .cropX)
        isRepeat = try c.decodeIfPresent(Bool.self, forKey: .isRepeat)
        color = try c.decodeIfPresent(ColorAdjust.self, forKey: .color)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        hold = try c.decodeIfPresent(Double.self, forKey: .hold)
    }
}

/// The Ken Burns effect (FX-004): over a whole scene the picture slowly zooms in or out, or
/// pans across. Mostly for photos, but works on video too.
public struct KenBurns: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case zoomIn, zoomOut, panLeft, panRight, panUp, panDown
        public var name: String {
            switch self {
            case .zoomIn: "Zoom in"
            case .zoomOut: "Zoom out"
            case .panLeft: "Pan left"
            case .panRight: "Pan right"
            case .panUp: "Pan up"
            case .panDown: "Pan down"
            }
        }
    }
    public var kind: Kind
    /// How far it zooms in (1.2 = 120%). Pans happen at this zoom, so there's room to move.
    public var amount: Double = 1.2
    public static let amounts = 1.05...1.6
    public init(kind: Kind, amount: Double = 1.2) { self.kind = kind; self.amount = amount }

    /// The framing at a point of the scene (`progress` 0 = its start, 1 = its end): the zoom
    /// and which part of the picture shows, `focusX`/`focusY` 0 = the left/top edge, 1 = the
    /// right/bottom edge, 0.5 = the middle. The movement is even, with a gentle start and end.
    public func frame(at progress: Double) -> (scale: Double, focusX: Double, focusY: Double) {
        let p = min(1, max(0, progress))
        // Mostly straight, softened at both ends (a half-strength smoothstep).
        let e = 0.5 * p + 0.5 * (p * p * (3 - 2 * p))
        switch kind {
        case .zoomIn: return (1 + (amount - 1) * e, 0.5, 0.5)
        case .zoomOut: return (amount - (amount - 1) * e, 0.5, 0.5)
        // The camera moves right: from the left part of the picture to the right part.
        case .panRight: return (amount, e, 0.5)
        case .panLeft: return (amount, 1 - e, 0.5)
        case .panDown: return (amount, 0.5, e)
        case .panUp: return (amount, 0.5, 1 - e)
        }
    }
}

/// A transition between two scenes (OVL-003).
public struct Transition: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// The picture dissolves from one scene to the other.
        case crossfade
        /// The outgoing scene zooms in fast and blurs; the incoming one arrives zoomed in and
        /// settles back to normal.
        case crossZoom

        public var name: String {
            switch self {
            case .crossfade: "Crossfade"
            case .crossZoom: "Cross zoom"
            }
        }
    }
    public var kind: Kind = .crossfade
    /// Seconds, centred on the cut: half before it, half after.
    public var duration: Double = 0.5
    public init(kind: Kind = .crossfade, duration: Double = 0.5) { self.kind = kind; self.duration = duration }
    public static let durations: ClosedRange<Double> = 0.1...2
}

extension Video {
    /// Whether spine piece `index` begins a scene: after a split (S), or where the recording
    /// changes (unless joined). The first piece is the start of the video, not a boundary.
    public func startsScene(_ index: Int) -> Bool {
        guard index > 0, index < spine.count else { return false }
        if spine[index].joinsScene { return false }
        return spine[index].startsScene || spine[index].source != spine[index - 1].source
    }

    /// The pieces of the spine that make up the scene containing piece `index`.
    public func scene(containing index: Int) -> Range<Int> {
        guard spine.indices.contains(index) else { return index..<index }
        var a = index, b = index + 1
        while a > 0, !startsScene(a) { a -= 1 }
        while b < spine.count, !startsScene(b) { b += 1 }
        return a..<b
    }
}

public struct Zoom: Codable, Sendable, Hashable {
    public var amount: Double = 1.11         // 111% default
    public var easeSeconds: Double = 0.4     // 0 = instant punch-in
    /// Centre of the zoom in normalised frame coordinates (0…1).
    public var centerX: Double = 0.5
    public var centerY: Double = 0.5
    public init(amount: Double = 1.11, easeSeconds: Double = 0.4) {
        self.amount = amount; self.easeSeconds = easeSeconds
    }
    /// The quick choices in the right-click menu (QUICK-006); any amount in `amounts` can be
    /// set in the scene inspector.
    public static let presets = [1.05, 1.11, 1.15, 1.2]
    public static let amounts = 1.01...2.0
    public static let eases = 0.0...1.5
}

/// Background blur (FX-001): the person stays sharp and everything behind them is blurred.
public struct Blur: Codable, Sendable, Hashable {
    /// How blurry the background is: the blur's size in pixels of a 1080p frame (scaled for
    /// other sizes). 10 was picked in the prototype (20 looked too blurry).
    public var radius: Double = Blur.defaultRadius
    public init(radius: Double = Blur.defaultRadius) { self.radius = radius }
    public static let defaultRadius = 10.0
    public static let radii = 2.0...40.0
}

extension SourceKind {
    /// Recordings that can have a person in them, so background blur makes sense
    /// (not screen recordings, images, sounds or blank scenes).
    public var canBlurBackground: Bool { self == .camera || self == .clip }
}

public enum LayerKind: String, Codable, Sendable, CaseIterable {
    case caption, title, screen, image, video, animatedText, sound, music
    /// Sound and music layers don't take part in visual stacking.
    public var isAudio: Bool { self == .sound || self == .music }
}

public struct Layer: Codable, Sendable, Identifiable, Hashable {
    public var id = LayerID()
    public var name: String
    public var kind: LayerKind
    public var items: [Item] = []
    public init(name: String, kind: LayerKind, items: [Item] = []) {
        self.name = name; self.kind = kind; self.items = items
    }
}

/// Where an item starts or ends (design doc §3.3).
public enum Anchor: Codable, Sendable, Hashable {
    /// "Start of the word 'Czech', plus 0.1 s". Follows the speech when things before it are cut.
    case word(WordID, edge: Edge, offset: Double)
    /// A fixed timeline time. Used when "Move with speech" is off, or for a music bed from 0:00.
    case absolute(Double)

    public enum Edge: String, Codable, Sendable { case start, end }

    /// At a fixed time (not attached to a word).
    public var isAbsolute: Bool { if case .absolute = self { true } else { false } }

    /// The same kind of anchor, `seconds` later: a word anchor keeps its word and moves its
    /// offset; a fixed time moves. Used for an item's end ("its start plus its length").
    public func shifted(by seconds: Double) -> Anchor {
        switch self {
        case .word(let id, let edge, let offset): .word(id, edge: edge, offset: offset + seconds)
        case .absolute(let t): .absolute(t + seconds)
        }
    }
}

/// A title, caption, image, sound… on a layer.
public struct Item: Codable, Sendable, Identifiable, Hashable {
    public var id = ItemID()
    public var start: Anchor
    public var end: Anchor
    public var content: ItemContent
    /// Position and size in normalised canvas coordinates (OVL-005, OVL-012).
    public var transform: Transform
    /// Set when the item came from a combo, so siblings can be highlighted together.
    public var groupID: GroupID?
    public var comboName: String?
    /// Green-screen removal for a video or image on a layer (FX-003), e.g. a like-and-subscribe
    /// overlay filmed on green. nil = no keying.
    public var chromaKey: ChromaKey?
    /// How a title appears and disappears (nil = it just appears).
    public var animateIn: TextAnimation?
    public var animateOut: TextAnimation?
    /// A title's look (QUICK-005); nil = the built-in style its content names.
    public var titleStyle: TitleStyle?
    /// Sound level of a sound, music or video item on a layer, 0…1 (nil = 100%).
    public var volume: Double?
    /// For a video or sound on a layer: how far into its file it starts playing, in seconds
    /// (nil = from the beginning). Dragging the item's start edge trims the file's start.
    public var mediaOffset: Double?
    /// A title starts a YouTube chapter (TXT-004) unless this is false.
    public var chapter: Bool?
    /// For a sound, music or video on a layer: seconds to fade in from silence at its start,
    /// and out to silence at its end (nil = none).
    public var fadeIn: Double?
    public var fadeOut: Double?
    /// "Lower under speech" (ducking): while someone is speaking in the scenes, this item
    /// plays at this level (0…1, e.g. 0.3) instead of its normal level. nil = off.
    public var duck: Double?
    /// A screen share recorded along to playback (REC-010): which part of the recording was
    /// made while which bit of the scene played. The item then follows that speech: each part
    /// is shown wherever its speech now is, so cutting a sentence under it cuts the matching
    /// screen footage too (design doc §3.8). nil = an ordinary item placed by `start`/`end`.
    public var speechSync: [SyncSpan]?
    /// Background blur (FX-001) on a camera video on a layer, e.g. a take recorded along to the
    /// scenes: keeps the person sharp and blurs what's behind them. nil = none.
    public var blur: Blur?
    /// A title's box width, as a fraction of the frame's width (`TitleStyle.widths`): the text
    /// wraps onto more lines to fit, and a box is drawn that wide. nil = as wide as the text.
    public var titleWidth: Double?
    /// A video or image on a layer shown in a shape (a rounded or round camera bubble,
    /// REC-006); nil = its own rectangle.
    public var shape: PictureShape?
    /// A video on a layer whose picture isn't shown, only heard (the "Screen only" layout:
    /// the camera's microphone still plays). nil = shown.
    public var hidesPicture: Bool?
    /// Ken Burns (FX-004) on an image or video on a layer: a slow zoom or pan inside its box,
    /// over the time it shows. nil = still.
    public var kenBurns: KenBurns?
    /// An AI animation (ANIM-001): what it was made from, so it can be changed or made again.
    /// Its picture is the video made from the page (`content` is that source). nil = not one.
    public var animation: AnimationInfo?

    public init(start: Anchor, end: Anchor, content: ItemContent,
                transform: Transform = Transform(), groupID: GroupID? = nil, comboName: String? = nil) {
        self.start = start; self.end = end; self.content = content; self.transform = transform
        self.groupID = groupID; self.comboName = comboName
    }

    /// Short label for the timeline and inspector header.
    public var label: String {
        switch content {
        case .title(let text, _): return text
        case .captions(let c): return c.translateTo.map { "\($0.name) subtitles" } ?? "Captions"
        case .image(let name), .sound(let name): return name
        case .media(let source, _): return source.description
        }
    }
}

/// One stretch of a recording made along to playback, and the bit of a scene's recording that
/// was playing meanwhile (same length).
public struct SyncSpan: Codable, Sendable, Hashable {
    /// Inside the screen recording.
    public var recording: TimeRange
    /// The scene's recording that was heard…
    public var source: SourceID
    /// …and which part of it.
    public var sourceRange: TimeRange
    public init(recording: TimeRange, source: SourceID, sourceRange: TimeRange) {
        self.recording = recording; self.source = source; self.sourceRange = sourceRange
    }
}

public enum ItemContent: Codable, Sendable, Hashable {
    case title(text: String, style: String)
    /// Captions over the item's words (Captions.swift). The text comes from the transcript.
    case captions(Captions)
    case image(name: String)
    case sound(name: String)
    /// A video source on a layer, e.g. a screen share. `speechLocked` = recorded over playback (REC-010).
    case media(SourceID, speechLocked: Bool)
}

/// How a title comes in or goes out (CAP-008 style text animation, for titles). Going out
/// plays the same movement backwards (Slide up comes in from below and goes out downwards).
public enum TextAnimation: String, Codable, Sendable, CaseIterable {
    case fade, pop, slide, drop, slideLeft, slideRight, zoom, blur, typewriter

    public var name: String {
        switch self {
        case .fade: "Fade"
        case .pop: "Pop"
        case .slide: "Slide up"
        case .drop: "Drop down"
        case .slideLeft: "Slide from left"
        case .slideRight: "Slide from right"
        case .zoom: "Zoom"
        case .blur: "Blur"
        case .typewriter: "Typewriter"
        }
    }

    /// How long it takes. Typing the letters out needs a little longer to read as typing.
    public var seconds: Double { self == .typewriter ? 0.9 : Self.seconds }
    public static let seconds = 0.35

    /// What an animation does to a title at one moment.
    public struct State: Sendable, Equatable {
        public var opacity = 1.0
        /// Size, around the title's centre (1 = normal).
        public var scale = 1.0
        /// Upward and rightward offsets in 1080p pixels.
        public var rise = 0.0
        public var shift = 0.0
        /// Blur radius in 1080p pixels (0 = sharp).
        public var blur = 0.0
        /// How much of the text shows, 0…1 of its letters (typewriter).
        public var reveal = 1.0
        public init() {}
        public static let still = State()
    }

    /// The state of a title at `t` seconds into its `length`-second life. Animations are
    /// shortened to fit very short titles.
    public static func state(at t: Double, length: Double, in a: TextAnimation?, out b: TextAnimation?) -> State {
        var s = State()
        func apply(_ kind: TextAnimation?, _ elapsed: Double) {
            guard let kind else { return }
            let d = min(kind.seconds, length / 3)
            guard d > 0, elapsed < d else { return }
            let p = max(0, elapsed / d)                          // 0 = hidden … 1 = fully in
            let ease = 1 - (1 - p) * (1 - p) * (1 - p)           // ease out (fast, then settles)
            switch kind {
            case .fade:
                s.opacity *= p
            case .pop:
                // Grows from 60% with a little overshoot (back-out easing).
                let c = 1.7, q = p - 1
                s.scale *= 0.6 + 0.4 * (1 + (c + 1) * q * q * q + c * q * q)
                s.opacity *= min(1, p * 3)
            case .slide:
                s.rise -= 40 * (1 - ease)                        // comes up from 40 px below
                s.opacity *= ease
            case .drop:
                s.rise += 60 * (1 - ease)                        // falls from 60 px above
                s.opacity *= ease
            case .slideLeft:
                s.shift -= 120 * (1 - ease)                      // from 120 px to the left
                s.opacity *= ease
            case .slideRight:
                s.shift += 120 * (1 - ease)
                s.opacity *= ease
            case .zoom:
                s.scale *= 1 + 0.5 * (1 - ease)                  // shrinks from 150% into place
                s.opacity *= ease
            case .blur:
                s.blur += 24 * (1 - ease)                        // comes into focus
                s.opacity *= min(1, p * 2)
            case .typewriter:
                s.reveal = min(s.reveal, p)                      // letters appear one by one
            }
        }
        apply(a, t)
        apply(b, length - t)
        return s
    }
}

/// Makes one colour (normally green) transparent (FX-003).
public struct ChromaKey: Codable, Sendable, Hashable {
    /// The colour to remove, as a hue in degrees (green ≈ 120).
    public var hue: Double = 120
    /// How far from that hue still counts as the background, in degrees either side.
    public var range: Double = 35
    public init(hue: Double = 120, range: Double = 35) { self.hue = hue; self.range = range }
    public static let green = ChromaKey()
}

/// Normalised: (0,0) is the top-left of the output frame, (1,1) the bottom-right.
/// `x`, `y` are the item's top-left corner, matching the inspector's X / Y fields
/// (e.g. a lower-third title at X 7%, Y 85%). `scale` 1 = the item's natural size.
public struct Transform: Codable, Sendable, Hashable {
    public var x: Double = 0.5
    public var y: Double = 0.5
    public var scale: Double = 1
    public init(x: Double = 0.5, y: Double = 0.5, scale: Double = 1) {
        self.x = x; self.y = y; self.scale = scale
    }
}

extension Project {
    /// Brings a project saved by an older version up to date.
    public mutating func migrate() {
        if schemaVersion < 2 {
            // Before scenes, a split (S) left two pieces that play straight on from one
            // another. Those were splits the user made, so they become scene boundaries.
            for v in videos.indices {
                for i in videos[v].spine.indices.dropFirst() {
                    let a = videos[v].spine[i - 1], b = videos[v].spine[i]
                    if a.source == b.source, abs(a.range.end - b.range.start) < 0.001 { videos[v].spine[i].startsScene = true }
                }
            }
        }
        schemaVersion = Project.currentSchemaVersion
    }

    /// A new, empty project with one long-form video, ready for media to be added.
    public static func empty(name: String) -> Project {
        var p = Project(name: name)
        p.videos = [Video(name: name)]
        return p
    }
}
