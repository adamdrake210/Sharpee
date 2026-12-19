import AppKit
import EditorCore

/// Save to Library (LIB-004): a stretch of the open video (selected words, or a scene)
/// becomes a clip in the shared library, so it can be dropped into any project, e.g. an intro
/// made once. It's rendered as it looks in the video (cuts, zoom, colour, titles, captions,
/// music), at the export's 1080p, through the same exporter.
extension EditorSession {
    /// Why a stretch can't be saved right now, or nil.
    var saveToLibraryBlocker: String? {
        if savingToLibrary != nil { return "A clip is already being saved to the library." }
        return renderBlocker              // an export can run at the same time
    }

    /// What the scene row's Save to Library… saves for a right-click at `t`: the dragged-out
    /// stretch if the click is inside it, else the scene there.
    func libraryStretch(at t: Double) -> (range: TimeRange, isSelection: Bool)? {
        if case .range(let r) = selection, r.contains(t) { return (r, true) }
        guard let piece = scenePiece(at: t), let first = sceneStart(of: piece.segment.id),
              let scene = sceneTime(first) else { return nil }
        return (scene, false)
    }

    /// The scene starting with piece `id`, as timeline seconds.
    func sceneTime(_ id: SegmentID) -> TimeRange? {
        guard let i = video.spine.firstIndex(where: { $0.id == id }) else { return nil }
        let pieces = video.scene(containing: i)
        let times = resolved.segments.filter { pieces.contains($0.index) }.map(\.timeline)
        guard let a = times.map(\.start).min(), let b = times.map(\.end).max() else { return nil }
        return TimeRange(a, b)
    }

    /// A name for a clip: its first few words ("Hi, I'm Sam, and today…"), or the project's name
    /// and where it starts.
    func suggestedClipName(for range: TimeRange) -> String {
        let words = resolved.keptWords.lazy
            .filter { id in self.resolved.wordTimes[id].map { $0.start >= range.start - 0.01 && $0.end <= range.end + 0.01 } ?? false }
            .prefix(6)
            .compactMap { self.project.word($0)?.word.text }
        let text = Array(words).joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if !text.isEmpty { return text }
        return "\(project.name) \(Timecode.string(range.start, decimals: 0))"
    }

    /// Renders `range` (timeline seconds) into the library folder as "<name>.mp4". Runs in the
    /// background (Jobs shows it); the library lists the clip when it's done.
    func saveToLibrary(_ range: TimeRange, name: String) {
        let name = Self.safeFileName(name)
        guard saveToLibraryBlocker == nil, !name.isEmpty, range.duration > 0.1 else { return }
        // Written somewhere temporary first, so the library never lists a half-written file.
        let folder = FileManager.default.temporaryDirectory.appending(path: "LibraryClip-\(UUID().uuidString)")
        let file = folder.appending(path: "\(name).mp4")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              var exporter = makeExporter(to: file, codec: .h264) else { return }
        exporter.timeRange = range
        savingToLibrary = (name, 0)
        savingToLibraryTask = Task { [weak self] in
            do {
                try await exporter.run { p in
                    Task { @MainActor in if self?.savingToLibrary != nil { self?.savingToLibrary?.progress = p } }
                }
                try MediaLibrary.shared.add([file])
                self?.libraryVisible = true
            } catch is CancellationError {
            } catch {
                self?.lastError = "Couldn't save \"\(name)\" to the library: \(error.localizedDescription)"
            }
            try? FileManager.default.removeItem(at: folder)
            self?.savingToLibrary = nil
        }
    }

    func cancelSavingToLibrary() {
        savingToLibraryTask?.cancel()
        savingToLibraryTask = nil
    }

    /// A name that works as a file name: no slashes or colons, not too long.
    static func safeFileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    /// Asks for the clip's name (suggesting one), then saves it. For the right-click menus.
    func askToSaveToLibrary(_ range: TimeRange) {
        if let blocker = saveToLibraryBlocker { lastError = blocker; return }
        let alert = NSAlert()
        alert.messageText = "Save to Library"
        alert.informativeText = "This stretch (\(Timecode.string(range.duration, decimals: 1))) is saved as it looks in the video, "
            + "as a clip you can drop into any project."
        let field = NSTextField(string: suggestedClipName(for: range))
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saveToLibrary(range, name: field.stringValue)
    }
}
