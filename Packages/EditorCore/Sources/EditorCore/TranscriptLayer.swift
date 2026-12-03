import Foundation

/// A transcript from a voiceover (`Video.transcriptLayer`): instead of the scenes' own words,
/// the transcript shows the words heard from the sounds on a layer, e.g. a "Voiceover" layer
/// recorded over footage whose own sound is muted. Each sound file is transcribed like any
/// recording; here its words are placed where they play on the timeline. Deleting words cuts
/// the layer's sounds there, and never the scenes, so the picture stays as it is.

/// A word heard from a sound on a layer, where it plays.
public struct LayerWord: Sendable, Hashable {
    public var word: Word
    /// The sound it's heard in.
    public var item: ItemID
    public var source: SourceID
    /// Timeline time.
    public var time: TimeRange
}

extension ResolvedVideo {
    /// The words of the sounds on a layer, in play order: for each sound, the words of its file
    /// that play within it (a trimmed sound only has the words of the part that's left).
    /// `skip`: files never transcribed (e.g. library music).
    public func layerWords(_ layerID: LayerID, project: Project, skip: Set<SourceID> = []) -> [LayerWord] {
        guard let layer = video.layer(layerID) else { return [] }
        var words: [LayerWord] = []
        for item in layer.items {
            guard case .media(let source, _) = item.content, item.speechSync == nil, !skip.contains(source),
                  let range = itemTimes[item.id], let transcript = project.transcript(for: source) else { continue }
            let offset = item.mediaOffset ?? 0
            for w in transcript.words {
                // Where the word plays: the item's start plus how far into the played part it is.
                let start = range.start + (w.range.start - offset)
                let middle = start + w.range.duration / 2
                guard middle >= range.start, middle < range.end else { continue }
                words.append(LayerWord(word: w, item: item.id, source: source,
                                       time: TimeRange(max(start, range.start), min(start + w.range.duration, range.end))))
            }
        }
        return words.sorted { $0.time.start < $1.time.start }
    }

    /// The words heard from the video's voiceover (`Video.voiceoverLayers`), in play order;
    /// empty when there's no voiceover or it isn't transcribed yet. The same part of a take
    /// used twice is listed each time it plays.
    public func voiceoverWords(project: Project, skip: Set<SourceID> = []) -> [LayerWord] {
        video.voiceoverLayers(in: project)
            .flatMap { layerWords($0, project: project, skip: skip) }
            .sorted { $0.time.start < $1.time.start }
    }

    /// The edit that cuts `range` (timeline time) out of the sounds on a layer, leaving silence
    /// there and everything else where it was: a sound inside it is deleted, one overlapping an
    /// end is shortened, and one around it is split in two. The scenes aren't touched.
    public func cutLayer(_ layerID: LayerID, range: TimeRange) -> [EditOperation] {
        guard let layer = video.layer(layerID), range.duration > 0 else { return [] }
        var ops: [EditOperation] = []
        var deleted: [ItemID] = []
        for item in layer.items {
            guard case .media = item.content, item.speechSync == nil, let r = itemTimes[item.id],
                  r.start < range.end, r.end > range.start else { continue }
            // Keep a piece only if it's long enough to hear (and to grab on the timeline).
            let keepsStart = range.start - r.start > 0.05, keepsEnd = r.end - range.end > 0.05
            // Fixed-time items (e.g. music from 0:00) stay at fixed times; others follow the speech.
            func at(_ t: Double) -> Anchor { if case .absolute = item.start { .absolute(t) } else { anchor(at: t) } }
            switch (keepsStart, keepsEnd) {
            case (false, false):
                deleted.append(item.id)
            case (true, false):                      // cut off its end
                var first = item
                first.end = at(range.start)
                first.fadeOut = nil
                ops.append(.updateItem(video.id, first))
            case (false, true):                      // cut off its start: it starts later in its file
                var rest = item
                rest.start = at(range.end)
                rest.mediaOffset = (item.mediaOffset ?? 0) + (range.end - r.start)
                rest.fadeIn = nil
                ops.append(.updateItem(video.id, rest))
            case (true, true):                       // a hole in the middle: two pieces
                var first = item, rest = item
                rest.id = ItemID()
                first.end = at(range.start)
                first.fadeOut = nil
                rest.start = at(range.end)
                rest.mediaOffset = (item.mediaOffset ?? 0) + (range.end - r.start)
                rest.fadeIn = nil
                ops.append(.updateItem(video.id, first))
                ops.append(.insertItem(video.id, layer.id, rest))
            }
        }
        if !deleted.isEmpty { ops.append(.deleteItems(video.id, deleted)) }
        return ops
    }
}

extension Script {
    /// The transcript of a voiceover layer: its words in play order, a new paragraph wherever
    /// the transcriber started one or a new take begins, and a placeholder for a take whose
    /// transcript isn't ready. (No pause pills or cut markers: those edit the scenes.)
    static func layerTokens(_ layerID: LayerID, project: Project, resolved: ResolvedVideo,
                            transcribing: [SourceID: Double], untranscribed: Set<SourceID>) -> [ScriptToken] {
        guard let layer = resolved.video.layer(layerID) else { return [] }
        var tokens: [ScriptToken] = []
        // Takes still being transcribed (or waiting their turn).
        var waiting: Set<SourceID> = []
        for item in layer.items.sorted(by: { (resolved.itemTimes[$0.id]?.start ?? 0) < (resolved.itemTimes[$1.id]?.start ?? 0) }) {
            guard case .media(let source, _) = item.content, !untranscribed.contains(source),
                  project.transcript(for: source) == nil, !waiting.contains(source) else { continue }
            waiting.insert(source)
            tokens.append(.paragraph(time: resolved.itemTimes[item.id]?.start ?? 0, language: .en))
            tokens.append(.transcribing(source: source, progress: transcribing[source] ?? -1))
        }
        var previous: LayerWord?
        var shown: Set<WordID> = []
        for lw in resolved.layerWords(layerID, project: project, skip: untranscribed) {
            // The same part of a take used twice shows once (a word is one place in the text).
            guard shown.insert(lw.word.id).inserted else { continue }
            if previous == nil || lw.word.paragraphStart || previous?.item != lw.item {
                tokens.append(.paragraph(time: lw.time.start, language: lw.word.language))
            } else if lw.word.language != previous?.word.language {
                tokens.append(.languageSwitch(lw.word.language))
            }
            tokens.append(.word(id: lw.word.id, text: lw.word.text, time: lw.time))
            previous = lw
        }
        return tokens
    }
}
