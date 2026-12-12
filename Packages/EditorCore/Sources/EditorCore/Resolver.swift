import Foundation

/// The resolver turns a video's edit (segments + anchors) into absolute timeline times
/// (design doc §3.3). It's a pure function of the project, so it's fast and easy to test,
/// and it's simply re-run after every change.
public struct ResolvedVideo: Sendable {
    public struct PlacedSegment: Sendable, Hashable {
        public var segment: Segment
        public var index: Int
        public var timeline: TimeRange       // where it sits in the edited video
        /// Converts a source time inside this segment to timeline time (at its speed).
        public func timelineTime(forSource t: Double) -> Double { timeline.start + (t - segment.range.start) / segment.rate }
        /// Converts a timeline time inside this segment to the recording's time (at its speed).
        public func sourceTime(forTimeline t: Double) -> Double { segment.range.start + (t - timeline.start) * segment.rate }
    }

    public let video: Video
    public private(set) var segments: [PlacedSegment] = []
    public private(set) var duration: Double = 0
    /// Timeline position of every word that survives the edit. Cut words are absent.
    public private(set) var wordTimes: [WordID: TimeRange] = [:]
    /// Kept words in play order.
    public private(set) var keptWords: [WordID] = []
    /// Timeline range of every layer item.
    public private(set) var itemTimes: [ItemID: TimeRange] = [:]
    /// For items locked to speech (REC-010): the parts of their recording that play, and where.
    public private(set) var lockedPieces: [ItemID: [LockedPiece]] = [:]

    /// A part of a speech-locked recording on the timeline.
    public struct LockedPiece: Sendable, Hashable {
        public var timeline: TimeRange
        /// Where it starts inside the recording.
        public var recordingStart: Double
    }
    /// Spine indices where a scene begins (EDIT-007), in order.
    public private(set) var sceneStarts: [Int] = []

    /// Where the zoom of spine piece `index` starts easing in: the start of the run of pieces
    /// before it in the same scene with the same zoom. Usually the scene's start (a cut inside
    /// a zoomed scene doesn't make it zoom in again), but a zoom on a few words only
    /// (setRangeZoom) eases in where those words begin.
    public func zoomStart(of index: Int) -> Double {
        let scene = video.scene(containing: index)
        var first = index
        while first > scene.lowerBound, video.spine[first - 1].zoom == video.spine[index].zoom { first -= 1 }
        return segments.indices.contains(first) ? segments[first].timeline.start : sceneTime(of: index).start
    }

    /// Where the scene containing spine piece `index` sits on the timeline.
    public func sceneTime(of index: Int) -> TimeRange {
        let r = video.scene(containing: index)
        guard let first = r.first, let last = r.last, segments.indices.contains(first), segments.indices.contains(last)
        else { return TimeRange(0, 0) }
        return TimeRange(segments[first].timeline.start, segments[last].timeline.end)
    }
    /// Every crossfade, with the stretch of timeline it covers (OVL-003).
    public private(set) var transitions: [PlacedTransition] = []

    /// A transition placed on the timeline. It's centred on the cut: during `window` the
    /// outgoing scene keeps playing past its end (from the recording beyond the cut) and the
    /// incoming one starts early, and the picture fades from one to the other. The timeline
    /// doesn't get any shorter, so words keep their times.
    public struct PlacedTransition: Sendable, Hashable {
        public var transition: Transition
        /// Spine index of the piece the transition leads into.
        public var index: Int
        /// The cut between the two scenes (timeline time).
        public var cut: Double
        /// The fade, around `cut`. Shorter than asked for when the recording has no picture
        /// beyond the cut (e.g. at its very start) or a piece is very short.
        public var window: TimeRange
    }

    private let project: Project
    /// Every word of the project: its recording and its position in that recording's transcript.
    private var wordIndex: [WordID: (source: SourceID, index: Int)] = [:]

    /// A word of any transcript (kept or cut), found quickly.
    public func transcriptWord(_ id: WordID) -> Word? {
        guard let (source, index) = wordIndex[id] else { return nil }
        return project.transcript(for: source)?.words[index]
    }

    public init(project: Project, video: Video) {
        self.project = project
        self.video = video

        // 1. Lay segments end to end.
        var t = 0.0
        for (i, seg) in video.spine.enumerated() {
            segments.append(PlacedSegment(segment: seg, index: i, timeline: TimeRange(t, t + seg.length)))
            t += seg.length
        }
        duration = t

        // 2. Map each word that falls inside a segment. A word counts as kept if its midpoint
        //    is inside the segment, so a cut that clips a word's edge doesn't lose the word.
        //    A word in a repeat (a teaser copy) belongs to the original, if the original plays.
        //    (`Transcript.indices(midpointIn:)` finds a piece's words with a binary search,
        //    so this stays quick with thousands of words and hundreds of cuts.)
        var owned: Set<WordID> = []
        // A freeze frame has no words (it's silent; its one frame may sit in a word).
        for placed in segments where placed.segment.isRepeat != true && placed.segment.hold == nil {
            guard let transcript = project.transcript(for: placed.segment.source) else { continue }
            for i in transcript.indices(midpointIn: placed.segment.range) { owned.insert(transcript.words[i].id) }
        }
        for placed in segments where placed.segment.hold == nil {
            guard let transcript = project.transcript(for: placed.segment.source) else { continue }
            let isRepeat = placed.segment.isRepeat == true
            for i in transcript.indices(midpointIn: placed.segment.range) {
                let w = transcript.words[i]
                guard !(isRepeat && owned.contains(w.id)), wordTimes[w.id] == nil else { continue }
                let s = max(w.range.start, placed.segment.range.start)
                let e = min(w.range.end, placed.segment.range.end)
                wordTimes[w.id] = TimeRange(placed.timelineTime(forSource: s), placed.timelineTime(forSource: e))
                keptWords.append(w.id)
            }
        }

        // Where every word of the project is (kept or not), for `transcriptWord` and for
        // anchors on cut words. One table, instead of searching every transcript each time.
        for t in project.transcripts {
            for (i, w) in t.words.enumerated() { wordIndex[w.id] = (t.source, i) }
        }

        // 3. Scenes and transitions.
        for placed in segments where video.startsScene(placed.index) {
            sceneStarts.append(placed.index)
            guard let transition = placed.segment.transition else { continue }
            let incoming = placed, outgoing = segments[placed.index - 1]
            let half = transition.duration / 2
            // Picture available before the incoming piece and after the outgoing one.
            let outgoingLength = project.source(outgoing.segment.source)?.duration ?? outgoing.segment.range.end
            // (Recording seconds become fewer or more video seconds at another speed; a freeze
            // frame has no picture beyond its frame.)
            let spareBefore = incoming.segment.hold == nil ? incoming.segment.range.start / incoming.segment.rate : 0
            let spareAfter = outgoing.segment.hold == nil ? (outgoingLength - outgoing.segment.range.end) / outgoing.segment.rate : 0
            let before = max(0, min(half, spareBefore, outgoing.timeline.duration / 2))
            let after = max(0, min(half, spareAfter, incoming.timeline.duration / 2))
            guard before + after > 0.01 else { continue }
            let cut = incoming.timeline.start
            transitions.append(PlacedTransition(transition: transition, index: placed.index, cut: cut,
                                                window: TimeRange(cut - before, cut + after)))
        }

        // 4. Resolve every item's anchors. A speech-locked item instead goes wherever the speech
        //    it was recorded against now is (each bit of it, in play order).
        for layer in video.layers {
            for item in layer.items {
                if let sync = item.speechSync, !sync.isEmpty {
                    let pieces = locate(sync)
                    lockedPieces[item.id] = pieces
                    if let first = pieces.map(\.timeline.start).min(), let last = pieces.map(\.timeline.end).max() {
                        itemTimes[item.id] = TimeRange(first, last)
                        continue
                    }
                }
                let s = resolve(item.start)
                let e = max(s, resolve(item.end))
                itemTimes[item.id] = TimeRange(s, e)
            }
        }
    }

    /// Where the speech of each sync span plays now: its source range intersected with every
    /// (non-repeat) piece of that recording on the timeline.
    private func locate(_ sync: [SyncSpan]) -> [LockedPiece] {
        var pieces: [LockedPiece] = []
        for span in sync {
            // A recording made along to playback plays at normal speed, so it only follows
            // speech that plays at normal speed (not sped up, slowed or frozen).
            for placed in segments where placed.segment.source == span.source && placed.segment.isRepeat != true
                && placed.segment.rate == 1 {
                let a = max(span.sourceRange.start, placed.segment.range.start)
                let b = min(span.sourceRange.end, placed.segment.range.end)
                guard b - a > 0.01 else { continue }
                pieces.append(LockedPiece(timeline: TimeRange(placed.timelineTime(forSource: a), placed.timelineTime(forSource: b)),
                                          recordingStart: span.recording.start + (a - span.sourceRange.start)))
            }
        }
        return pieces.sorted { $0.timeline.start < $1.timeline.start }
    }

    /// Timeline time of an anchor. If the anchored word has been cut, the anchor moves to the
    /// next surviving word (or the previous one at the very end), as in design doc §3.3.
    public func resolve(_ anchor: Anchor) -> Double {
        switch anchor {
        case .absolute(let t):
            return t
        case .word(let id, let edge, let offset):
            if let r = wordTimes[id] { return (edge == .start ? r.start : r.end) + offset }
            guard let (source, index) = wordIndex[id],
                  let words = project.transcript(for: source)?.words else { return 0 }
            if let next = words[(index + 1)...].first(where: { wordTimes[$0.id] != nil }) {
                return wordTimes[next.id]!.start + offset
            }
            if let prev = words[..<index].last(where: { wordTimes[$0.id] != nil }) {
                return wordTimes[prev.id]!.end + offset
            }
            return 0
        }
    }

    /// Which segment plays at a timeline time.
    public func segment(at time: Double) -> PlacedSegment? {
        segments.first { $0.timeline.contains(time) } ?? (time >= duration ? segments.last : nil)
    }

    /// The kept word being spoken at (or most recently before) a timeline time.
    /// Used to highlight the current word as the playhead moves.
    public func word(at time: Double) -> WordID? {
        // Binary search over kept words, which are in timeline order.
        var lo = 0, hi = keptWords.count - 1, best: WordID?
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = wordTimes[keptWords[mid]]!
            if r.start <= time { best = keptWords[mid]; lo = mid + 1 } else { hi = mid - 1 }
        }
        return best
    }

    /// The top layer of `kind` (called `name`, if given) with nothing on it during `span`:
    /// where a new item can go without covering another one. nil if there's none.
    public func freeLayer(_ kind: LayerKind, named name: String? = nil, during span: TimeRange) -> LayerID? {
        video.layers.last { layer in
            layer.kind == kind && (name == nil || layer.name == name)
                && !layer.items.contains { itemTimes[$0.id]?.overlaps(span) ?? false }
        }?.id
    }

    /// An anchor at timeline time `t` of the same kind as `other`: a fixed time if `other` is
    /// one (e.g. music from 0:00 stays at fixed times), otherwise on the word there.
    public func anchor(at t: Double, keepingKindOf other: Anchor) -> Anchor {
        other.isAbsolute ? .absolute(t) : anchor(at: t)
    }

    /// The anchor for something placed at a timeline time: the word under the playhead, plus
    /// an offset (design doc §3.3: "insert a title at the playhead").
    public func anchor(at time: Double) -> Anchor {
        guard let id = word(at: time), let r = wordTimes[id] else { return .absolute(time) }
        return .word(id, edge: .start, offset: time - r.start)
    }
}
