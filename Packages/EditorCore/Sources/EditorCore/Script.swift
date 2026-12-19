import Foundation

/// What the transcript view draws: the edited script as a flat list of tokens, in play order.
/// Building it here (not in the view) keeps the rules testable and the view simple.
public enum ScriptToken: Sendable, Hashable {
    /// Start of a paragraph: timecode and language shown above it or in the gutter.
    case paragraph(time: Double, language: Language)
    case word(id: WordID, text: String, time: TimeRange)
    /// The language changes mid-paragraph: a small inline tag.
    case languageSwitch(Language)
    /// A pause between two kept words, shown as `· 1.2s ·`. `afterWord` identifies it.
    case gap(afterWord: WordID, duration: Double)
    /// Words that were cut. Hover shows them; clicking restores them.
    case cut(CutMarker)
    /// Hairline divider where one recording ends and the next starts.
    case recordingDivider(source: SourceID, number: Int, name: String)
    /// A recording whose transcript isn't ready yet. `progress` is 0…1 while transcribing,
    /// or -1 if transcription hasn't started.
    case transcribing(source: SourceID, progress: Double)
}

public struct CutMarker: Sendable, Hashable {
    public var source: SourceID
    /// The source range that was removed; `EditOperation.restore` puts it back.
    public var range: TimeRange
    public var removedText: String
    public var duration: Double { range.duration }
}

public enum Script {
    /// Pauses shorter than this aren't shown as pills.
    public static let minimumGap = 0.5

    /// Builds the script tokens for a video.
    /// - Parameter transcribing: progress (0…1) for sources whose transcript is still being made.
    /// - Parameter untranscribed: sources that are never transcribed (library intros, music):
    ///   shown as a named divider only, like a blank scene.
    /// - Parameter resolved: the video already resolved, if the caller has it (saves doing it again).
    public static func tokens(project: Project, video: Video, transcribing: [SourceID: Double] = [:],
                              untranscribed: Set<SourceID> = [], resolved: ResolvedVideo? = nil) -> [ScriptToken] {
        let resolved = resolved ?? ResolvedVideo(project: project, video: video)
        // The transcript can show a voiceover's words instead (TranscriptLayer.swift).
        if let layer = video.transcriptLayer, video.layer(layer) != nil {
            return layerTokens(layer, project: project, resolved: resolved,
                               transcribing: transcribing, untranscribed: untranscribed)
        }
        var tokens: [ScriptToken] = []
        var previousSegment: Segment?
        var previousWord: (word: Word, index: Int)?      // last kept word, with its index in its transcript
        var paragraphLanguage: Language?
        var lastLanguage: Language?
        var recordingNumbers: [SourceID: Int] = [:]
        var placeholderShown: Set<SourceID> = []

        for placed in resolved.segments {
            let seg = placed.segment
            let source = seg.source
            // Blank scenes (EDIT-008) aren't recordings: no number, nothing to transcribe.
            // (A still image, e.g. an end card, has nothing to transcribe either.)
            let isBlank = project.source(source)?.isBlank == true || project.source(source)?.kind == .image
                || untranscribed.contains(source)
            if recordingNumbers[source] == nil, !isBlank { recordingNumbers[source] = recordingNumbers.count + 1 }

            // A new recording starts: divider (but not before the very first one, unless it
            // has no words, so it still shows up in the transcript).
            if previousSegment.map({ $0.source != source }) ?? isBlank {
                let name = project.source(source)?.isBlank == true ? "Blank scene" : project.source(source)?.name ?? "Recording"
                tokens.append(.recordingDivider(source: source, number: recordingNumbers[source] ?? 0, name: name))
                previousWord = nil
                paragraphLanguage = nil
            }
            // Same recording, but something was cut between the two pieces. (Not around copied
            // moments, e.g. a teaser: jumping between them isn't a cut.)
            // (A freeze frame isn't a jump either: it holds a frame and the recording carries on.)
            if seg.hold != nil { continue }
            if let prev = previousSegment, prev.source == source, prev.isRepeat != true, seg.isRepeat != true,
               seg.range.start > prev.range.end + 0.001 {
                let removed = TimeRange(prev.range.end, seg.range.start)
                let words = project.transcript(for: source).map { t in t.indices(midpointIn: removed).map { t.words[$0] } } ?? []
                if !words.isEmpty {
                    tokens.append(.cut(CutMarker(source: source, range: removed,
                                                 removedText: words.map(\.text).joined(separator: " "))))
                }
            }
            previousSegment = seg

            guard let transcript = project.transcript(for: source) else {
                if !isBlank, !placeholderShown.contains(source) {
                    tokens.append(.paragraph(time: placed.timeline.start, language: lastLanguage ?? .en))
                    tokens.append(.transcribing(source: source, progress: transcribing[source] ?? -1))
                    placeholderShown.insert(source)
                }
                continue
            }

            for index in transcript.indices(midpointIn: seg.range) {
                let w = transcript.words[index]
                guard let time = resolved.wordTimes[w.id],
                      // Only where it plays (a teaser copy's words show at the original).
                      time.start >= placed.timeline.start - 0.001, time.start < placed.timeline.end + 0.001 else { continue }

                // Pause pill between consecutive kept words (measured on the timeline, so a
                // shortened pause shows its new length). Before a new paragraph it ends the
                // previous one, so every pause is visible (EDIT-006).
                if let prev = previousWord, let prevTime = resolved.wordTimes[prev.word.id] {
                    let pause = time.start - prevTime.end
                    // (A small tolerance: a pause of exactly 0.5 s can come out as 0.4999999 after
                    // the timeline times are added up differently, e.g. once a piece is split.)
                    if pause >= minimumGap - 1e-6 { tokens.append(.gap(afterWord: prev.word.id, duration: pause)) }
                }
                if w.paragraphStart || paragraphLanguage == nil {
                    tokens.append(.paragraph(time: time.start, language: w.language))
                    paragraphLanguage = w.language
                } else if w.language != lastLanguage {
                    tokens.append(.languageSwitch(w.language))
                }
                tokens.append(.word(id: w.id, text: w.text, time: time))
                previousWord = (w, index)
                lastLanguage = w.language
            }
        }
        return tokens
    }

    /// "2,814 words · EN + CS detected" in the transcript header.
    public static func summary(project: Project, video: Video, resolved: ResolvedVideo? = nil) -> (words: Int, languages: [Language]) {
        let resolved = resolved ?? ResolvedVideo(project: project, video: video)
        if let layer = video.transcriptLayer, video.layer(layer) != nil {
            let words = resolved.layerWords(layer, project: project)
            return (words.count, byUse(words.map(\.word.language)))
        }
        let langs = resolved.keptWords.compactMap { resolved.transcriptWord($0)?.language }
        return (resolved.keptWords.count, byUse(langs))
    }

    /// Each language once, the most used first (on a tie, the one heard first).
    static func byUse(_ languages: [Language]) -> [Language] {
        var counts: [Language: Int] = [:]
        for l in languages { counts[l, default: 0] += 1 }
        let order = Language.unique(languages)
        return order.sorted { counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
    }
}

/// Formats seconds as the mockups do: "02:14.08" (minutes:seconds.hundredths) or "02:13.4".
public enum Timecode {
    public static func string(_ seconds: Double, decimals: Int = 2) -> String {
        guard seconds.isFinite else { return "--:--" }
        let s = max(0, seconds)
        let whole = Int(s)
        let scale = decimals == 1 ? 10.0 : 100.0
        let frac = Int(((s - Double(whole)) * scale).rounded(.down))
        let hours = whole / 3600
        let base = hours > 0
            ? String(format: "%d:%02d:%02d", hours, (whole / 60) % 60, whole % 60)
            : String(format: "%02d:%02d", whole / 60, whole % 60)
        return decimals == 0 ? base : base + String(format: decimals == 1 ? ".%01d" : ".%02d", frac)
    }
}
