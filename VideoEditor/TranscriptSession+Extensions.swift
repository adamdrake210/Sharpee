import AppKit
import EditorCore

/// Small helpers the transcript pane needs from the session. Kept in an extension (rather than
/// in `EditorSession.swift`) so the transcript branch doesn't collide with other panes' edits.
extension EditorSession {
    /// K: pause (does nothing if already paused).
    func pausePlayback() {
        if isPlaying { togglePlay() }
    }

    /// The kept words as plain text, one paragraph per block (TXT-003 "Copy script").
    /// Cut words are left out, because they're not in the edited video.
    /// YouTube chapter timestamps from the titles (TXT-004).
    var chapters: [Chapters.Chapter] { Chapters.list(resolved) }

    /// Copies the chapters for the description. If YouTube won't show them as chapters, says why.
    func copyChapters() {
        let list = chapters
        guard !list.isEmpty else {
            notice = ("No chapters yet", "Each title on the video starts a chapter, named by its text. Add titles (T) where the chapters begin.")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Chapters.text(list, duration: duration), forType: .string)
        let problems = Chapters.problems(list, duration: duration)
        if !problems.isEmpty {
            notice = ("Copied \(list.count) chapters, but YouTube won't show them yet", problems.joined(separator: "\n\n"))
        }
    }

    var scriptPlainText: String {
        var paragraphs: [[String]] = []
        for token in scriptTokens {
            switch token {
            case .paragraph:
                paragraphs.append([])
            case .word(_, let text, _):
                if paragraphs.isEmpty { paragraphs.append([]) }
                paragraphs[paragraphs.count - 1].append(text)
            default:
                break
            }
        }
        return paragraphs.filter { !$0.isEmpty }
            .map { $0.joined(separator: " ") }
            .joined(separator: "\n\n")
    }

    /// The text of a run of kept words (either order), joined with spaces. Used by ⌘C.
    func plainText(from a: WordID, through b: WordID) -> String {
        let kept = resolved.keptWords
        guard let i = kept.firstIndex(of: a), let j = kept.firstIndex(of: b) else { return "" }
        let wanted = Set(kept[min(i, j)...max(i, j)])
        var words: [String] = []
        for token in scriptTokens {
            if case .word(let id, let text, _) = token, wanted.contains(id) { words.append(text) }
        }
        return words.joined(separator: " ")
    }

    /// The kept words that fall inside the selected layer item's time range: the transcript
    /// underlines these and puts the item's letter chip before the first one (handoff §3.3).
    var selectedItemAnchoredWords: (kind: LayerKind, words: Set<WordID>)? {
        guard let (item, layer) = selectedItem, let range = resolved.itemTimes[item.id] else { return nil }
        let r = resolved
        var words = Set<WordID>()
        // A word belongs to the item if it starts inside the item's range. The tiny tolerance
        // covers anchors that sit exactly on a word's start.
        for id in r.keptWords {
            guard let t = r.wordTimes[id] else { continue }
            if t.start >= range.start - 0.001 && t.start < range.end - 0.001 { words.insert(id) }
        }
        return words.isEmpty ? nil : (layer.kind, words)
    }
}
