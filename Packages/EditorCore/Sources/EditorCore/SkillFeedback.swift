import Foundation

/// "Update Skill from My Changes" (AI-006, learn from corrections): after the AI edits a whole
/// video with a skill (an editing template), the user fixes things by hand. This finds what they
/// changed, so Claude can rewrite the skill to need fewer of those fixes next time.
///
/// Nothing is saved when the AI finishes. The video as the AI left it is rebuilt from the
/// audit log (`log/operations.jsonl`): the AI's `addVideo` (its copy of the user's video) plus the
/// run's later edits, replayed on the project. So it also works for videos edited before this
/// existed. Then that version is compared with the video as it is now.
public enum SkillFeedback {

    /// A video as an AI run left it.
    public struct AIEdit: Sendable {
        public var video: Video
        /// The skill in the copy's name ("Interview · Talking-head monologue"), if any.
        public var skill: String?
        public var date: Date
    }

    /// Rebuilds the video `videoID` as the AI run that made it left it. nil when the log has no
    /// AI run that created this video (e.g. the user made it themselves).
    public static func aiEdit(of videoID: VideoID, project: Project, log: [Transaction]) -> AIEdit? {
        func creates(_ op: EditOperation) -> Video? {
            if case .addVideo(let v) = op, v.id == videoID { return v }
            return nil
        }
        guard let start = log.lastIndex(where: { $0.origin.isAI && $0.ops.contains { creates($0) != nil } }),
              let opIndex = log[start].ops.firstIndex(where: { creates($0) != nil }),
              let original = creates(log[start].ops[opIndex]) else { return nil }
        let first = log[start]

        // The run's edits: the same run id when the log has one (logs from 2026-12-12 on);
        // before that, the same AI's edits that follow straight on (no one else's in between,
        // nothing more than 10 minutes after the one before).
        var run: [Transaction] = []
        var last = first.timestamp
        for tx in log[(start + 1)...] {
            if let id = first.runID {
                if tx.runID == id { run.append(tx) }
                continue
            }
            guard tx.origin == first.origin, tx.timestamp.timeIntervalSince(last) < 600 else { break }
            run.append(tx)
            last = tx.timestamp
        }

        var p = project
        if let i = p.videos.firstIndex(where: { $0.id == videoID }) { p.videos[i] = original } else { p.videos.append(original) }
        // Each step all or nothing, like the editor: a step that no longer applies is skipped.
        func replay(_ ops: some Sequence<EditOperation>) {
            var draft = p
            do { for op in ops { try draft.apply(op) } } catch { return }
            p = draft
        }
        replay(first.ops[(opIndex + 1)...])
        for tx in run { replay(tx.ops) }

        guard let video = p.video(videoID) else { return nil }
        let skill = original.name.range(of: " · ", options: .backwards).map { String(original.name[$0.upperBound...]) }
        return AIEdit(video: video, skill: skill, date: run.last?.timestamp ?? first.timestamp)
    }

    // MARK: - What changed

    /// The user's changes from the AI's version `ai` to the video `now`, one line each, written to
    /// them ("You put back…"): words put back or cut, zooms, and items (titles, captions, images,
    /// B-roll, sounds) deleted, added or changed. Empty when nothing changed.
    public static func changes(from ai: Video, to now: Video, project: Project) -> [String] {
        let before = ResolvedVideo(project: project, video: ai)
        let after = ResolvedVideo(project: project, video: now)
        var lines = wordChanges(before, after, project: project)
            + zoomChanges(before, after, project: project)
            + itemChanges(before, after, project: project)
        if lines.isEmpty { return [] }
        if abs(before.duration - after.duration) >= 0.5 {
            lines.insert("The AI's version was \(clock(before.duration)) long; yours is \(clock(after.duration)).", at: 0)
        }
        return lines
    }

    /// The most lines of one kind (a long list of small cuts says the same thing many times).
    static let maxLines = 60

    private enum WordChange { case putBack, cut, added }

    private static func wordChanges(_ before: ResolvedVideo, _ after: ResolvedVideo, project: Project) -> [String] {
        let keptBefore = Set(before.keptWords), keptAfter = Set(after.keptWords)
        let aiSources = Set(before.video.spine.map(\.source))
        var lines: [String] = []
        for source in sources(before.video, after.video) {
            guard let words = project.transcript(for: source)?.words else { continue }
            func change(_ w: Word) -> WordChange? {
                switch (keptBefore.contains(w.id), keptAfter.contains(w.id)) {
                case (false, true): aiSources.contains(source) ? .putBack : .added
                case (true, false): .cut
                default: nil
                }
            }
            forEachRun(of: words, change) { kind, range in
                let first = words[range.lowerBound].id
                let quote = quoted(words, range)
                switch kind {
                case .putBack:
                    lines.append("You put back words the AI had cut, \(place(after, first)): \(quote)")
                case .cut:
                    lines.append("You cut words the AI had kept, \(place(before, first)): \(quote)")
                case .added:
                    lines.append("You added a recording the AI's version didn't have, \(place(after, first)): \(quote)")
                }
            }
        }
        return capped(lines)
    }

    private static func zoomChanges(_ before: ResolvedVideo, _ after: ResolvedVideo, project: Project) -> [String] {
        let zoomedBefore = zoomedWords(before, project: project), zoomedAfter = zoomedWords(after, project: project)
        var lines: [String] = []
        for source in sources(before.video, after.video) {
            guard let words = project.transcript(for: source)?.words else { continue }
            // Only words in both versions: a word that was cut or put back is reported above.
            func change(_ w: Word) -> Bool? {
                guard let a = zoomedBefore[w.id], let b = zoomedAfter[w.id], a != b else { return nil }
                return b
            }
            forEachRun(of: words, change) { added, range in
                let first = words[range.lowerBound].id
                lines.append(added
                    ? "You added a zoom, \(place(after, first)), on: \(quoted(words, range))"
                    : "You took off the AI's zoom, \(place(after, first)), on: \(quoted(words, range))")
            }
        }
        return capped(lines)
    }

    private static func itemChanges(_ before: ResolvedVideo, _ after: ResolvedVideo, project: Project) -> [String] {
        let old = items(before.video), new = items(after.video)
        var lines: [(time: Double, text: String)] = []
        var added = new.filter { old[$0.key] == nil }
        for (id, (item, layer)) in old where new[id] == nil {
            let t = before.itemTimes[id]
            // Deleted, and the same kind of thing added over the same stretch (e.g. captions made
            // again in another style): one "replaced" line, not two.
            let what = describe(item, layer, project)
            if let t, let (newID, (newItem, newLayer)) = added.first(where: { pair in
                guard let u = after.itemTimes[pair.key] else { return false }
                return describe(pair.value.0, pair.value.1, project).hasPrefix(kind(item)) && u.overlaps(t)
                    && pair.value.1.kind == layer.kind
            }) {
                added[newID] = nil
                let u = after.itemTimes[newID]
                lines.append((t.start, "You replaced the AI's \(what)\(span(t, before.duration)) with \(describe(newItem, newLayer, project))\(span(u, after.duration))."))
                continue
            }
            lines.append((t?.start ?? 0, "You deleted the AI's \(what)\(span(t, before.duration))."))
        }
        for (id, (item, layer)) in added {
            let t = after.itemTimes[id]
            lines.append((t?.start ?? 0, "You added \(describe(item, layer, project))\(span(t, after.duration))."))
        }
        for (id, (a, layer)) in old {
            guard let (b, _) = new[id], a != b else { continue }
            var what: [String] = []
            if case .title(let x, _) = a.content, case .title(let y, _) = b.content, x != y {
                what.append("text \"\(x)\" → \"\(y)\"")
            }
            if a.start != b.start || a.end != b.end {
                let ta = before.itemTimes[id], tb = after.itemTimes[id]
                what.append("timing \(ta.map(range) ?? "?") → \(tb.map(range) ?? "?")")
            }
            if a.transform != b.transform { what.append("moved or resized on screen") }
            var rest = a
            rest.start = b.start; rest.end = b.end; rest.transform = b.transform
            if case .title(_, let style) = a.content, case .title(let text, _) = b.content { rest.content = .title(text: text, style: style) }
            if rest != b { what.append("other settings (look, animation, volume…)") }
            let t = after.itemTimes[id]
            lines.append((t?.start ?? 0, "You changed the AI's \(describe(a, layer, project))\(span(t, after.duration)): "
                          + what.joined(separator: "; ") + "."))
        }
        return capped(lines.sorted { $0.time < $1.time }.map(\.text))
    }

    // MARK: - The request to Claude

    /// What Claude is asked: the skill, the AI run's result as the user corrected it, and their note.
    /// Claude answers with JSON: `summary` (what it changed and why) and `body` (the new skill).
    public static func prompt(skill: Skill, changes: [String], note: String) -> String {
        """
        You help improve an editing skill: written instructions an AI follows when it edits the user's \
        YouTube videos in their video editor (it cuts words and pauses, adds zooms, titles, captions, \
        B-roll and so on, using the editor's tools).

        The AI edited a whole video following the skill below. The user then corrected the result by \
        hand. Their corrections are listed below (written to them, as "you"; times are in the edited \
        video; words in [brackets] are the ones changed, with a few words around them for context).

        Rewrite the skill so that next time the AI's edit needs fewer of these corrections:
        - Look for patterns (e.g. they put back many fillers, or most cuts near the end) and turn them \
        into general rules. A one-off correction about this video's content isn't a rule: leave it out.
        - Keep everything the corrections don't contradict, and keep the skill's structure, voice \
        and level of detail. Change only what the corrections show; don't pad it.
        - Never mention this video's particular words or times as rules (an example is fine).
        - If the corrections show nothing worth changing, return the skill unchanged and say so.

        <skill name="\(skill.name)">
        \(skill.body)
        </skill>

        <corrections>
        \(changes.isEmpty ? "(none)" : changes.map { "- \($0)" }.joined(separator: "\n"))
        </corrections>
        \(note.isEmpty ? "" : "\n<adams_note>\n\(note)\n</adams_note>\n")
        Answer with `summary`: a short list of what you changed in the skill and why, one line per \
        change, starting each with "- " (plain text, written to the user as "you"); and `body`: the whole \
        new skill text (Markdown, without the name/use-when header).
        """
    }

    /// The JSON shape of Claude's answer (structured output).
    public static var answerSchema: [String: Any] { [
        "type": "object",
        "properties": ["summary": ["type": "string"], "body": ["type": "string"]],
        "required": ["summary", "body"],
        "additionalProperties": false,
    ] }

    // MARK: - Helpers

    /// The recordings in either version, in the order they first play.
    private static func sources(_ a: Video, _ b: Video) -> [SourceID] {
        var list: [SourceID] = []
        for seg in a.spine + b.spine where !list.contains(seg.source) { list.append(seg.source) }
        return list
    }

    /// Calls `body` once for each run of neighbouring words with the same change.
    private static func forEachRun<C: Equatable>(of words: [Word], _ change: (Word) -> C?, _ body: (C, Range<Int>) -> Void) {
        var i = 0
        while i < words.count {
            guard let kind = change(words[i]) else { i += 1; continue }
            var j = i + 1
            while j < words.count, change(words[j]) == kind { j += 1 }
            body(kind, i..<j)
            i = j
        }
    }

    /// Kept words, and whether each is zoomed in this version.
    private static func zoomedWords(_ r: ResolvedVideo, project: Project) -> [WordID: Bool] {
        var zoomed: [WordID: Bool] = [:]
        for placed in r.segments where placed.segment.hold == nil {
            guard let t = project.transcript(for: placed.segment.source) else { continue }
            for i in t.indices(midpointIn: placed.segment.range) where r.wordTimes[t.words[i].id] != nil {
                zoomed[t.words[i].id] = placed.segment.zoom != nil
            }
        }
        return zoomed
    }

    private static func items(_ v: Video) -> [ItemID: (Item, Layer)] {
        var all: [ItemID: (Item, Layer)] = [:]
        for layer in v.layers { for item in layer.items { all[item.id] = (item, layer) } }
        return all
    }

    /// The kind of item, as `describe` starts: "title", "captions", "image"…
    private static func kind(_ item: Item) -> String {
        switch item.content {
        case .title: "title"
        case .captions(let c): c.translateTo.map { "\($0.name) subtitles" } ?? "captions"
        case .image: "image"
        case .sound: "sound"
        case .media: "video clip"
        }
    }

    private static func describe(_ item: Item, _ layer: Layer, _ project: Project) -> String {
        let what: String = switch item.content {
        case .title(let text, _): "title \"\(text)\""
        case .captions(let c): c.translateTo.map { "\($0.name) subtitles" } ?? "captions"
        case .image(let name): "image \"\(name)\""
        case .sound(let name): "sound \"\(name)\""
        case .media(let id, _): "video clip \"\(project.source(id)?.name ?? "?")\""
        }
        return "\(what) on the \"\(layer.name)\" layer"
    }

    /// "…the words before [the changed words] the words after…"
    static func quoted(_ words: [Word], _ range: Range<Int>, context: Int = 5) -> String {
        func text(_ r: Range<Int>) -> String { words[r].map(\.text).joined(separator: " ") }
        var inner = text(range)
        if range.count > 30 {
            inner = text(range.lowerBound..<range.lowerBound + 15) + " … " + text(range.upperBound - 10..<range.upperBound)
        }
        let lead = text(max(0, range.lowerBound - context)..<range.lowerBound)
        let tail = text(range.upperBound..<min(words.count, range.upperBound + context))
        return "\"" + [lead, "[\(inner)]", tail].filter { !$0.isEmpty }.joined(separator: " ") + "\""
    }

    /// "at 3:12 of 7:58 (40% through)"
    private static func place(_ r: ResolvedVideo, _ word: WordID) -> String {
        guard let t = r.wordTimes[word]?.start else { return "" }
        return "at \(clock(t)) of \(clock(r.duration)) (\(percent(t, r.duration))% through)"
    }

    private static func span(_ t: TimeRange?, _ duration: Double) -> String {
        guard let t else { return "" }
        return " at \(range(t)) (\(percent(t.start, duration))% through)"
    }

    private static func percent(_ t: Double, _ duration: Double) -> Int {
        duration > 0 ? Int((t / duration * 100).rounded()) : 0
    }

    private static func range(_ t: TimeRange) -> String { "\(clock(t.start))–\(clock(t.end))" }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static func capped(_ lines: [String]) -> [String] {
        lines.count <= maxLines ? lines : Array(lines.prefix(maxLines)) + ["…and \(lines.count - maxLines) more like these."]
    }
}

extension Origin {
    /// The in-app assistant or an outside agent (not the user, not the recorder).
    public var isAI: Bool {
        switch self {
        case .assistant, .agent: true
        case .user, .recorder: false
        }
    }
}
