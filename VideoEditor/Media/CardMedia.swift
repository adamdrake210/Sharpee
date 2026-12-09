import AppKit
import Foundation
import EditorCore

/// Files on a camera or a memory card (the Osmo Pocket as a drive, an SD card) are copied into
/// the project's `media` folder when they're added, so the video still plays once the card is
/// out or the camera is back in webcam mode. Everything else stays where it is (design doc §3.6).
extension MediaFiles {
    /// On a camera or memory card: a removable drive, or a camera's DCIM folder on any drive
    /// that isn't this Mac's own disk. (An external SSD you keep footage on isn't copied.)
    nonisolated static func isOnCard(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/Volumes/"), path.contains("/DCIM/") { return true }
        return (try? url.resourceValues(forKeys: [.volumeIsRemovableKey]))?.volumeIsRemovable == true
    }

    /// The project's own media folder.
    nonisolated static func mediaFolder(_ package: URL) -> URL { package.appending(path: "media") }

    /// A copy already in the project's media folder: same name, same size.
    nonisolated static func existingCopy(of url: URL, package: URL) -> URL? {
        let copy = mediaFolder(package).appending(path: url.lastPathComponent)
        guard FileManager.default.fileExists(atPath: copy.path),
              MediaLibrary.fileSize(copy) == MediaLibrary.fileSize(url) else { return nil }
        return copy
    }

    /// Copies a file into the project's media folder (off the main thread, in 8 MB pieces so
    /// `progress` can follow it), or reuses a copy already there. A copy that's cut short (the
    /// card pulled out) leaves only a ".partial" file behind, never a half file under its name.
    nonisolated static func copyIntoProject(_ url: URL, package: URL,
                                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        if let copy = existingCopy(of: url, package: package) { return copy }
        let folder = mediaFolder(package)
        return try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = Self.unusedName(for: url.lastPathComponent, in: folder)
            let partial = folder.appending(path: target.lastPathComponent + ".partial")
            try? FileManager.default.removeItem(at: partial)
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            do {
                let input = try FileHandle(forReadingFrom: url)
                let output = try FileHandle(forWritingTo: partial)
                defer { try? input.close(); try? output.close() }
                let total = Double(max(1, MediaLibrary.fileSize(url)))
                var done = 0.0
                while let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                    done += Double(chunk.count)
                    progress(done / total)
                }
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            try FileManager.default.moveItem(at: partial, to: target)
            return target
        }.value
    }

    /// "DJI_0016.MP4", or "DJI_0016 2.MP4" if that name is taken (by a different file).
    nonisolated private static func unusedName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appending(path: name), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return url
    }

    /// Reads a file for adding to a project: from a camera or card, copied in first (and then
    /// kept as the project's own file, under its original name).
    static func probeForProject(_ url: URL, package: URL?,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> SourceMedia {
        guard let package, isOnCard(url) else { return try await probe(url) }
        let copy = try await copyIntoProject(url, package: package, progress: progress)
        var source = try await probe(copy)
        source.name = url.lastPathComponent
        source.location = .collected(relativePath: "media/" + copy.lastPathComponent)
        return source
    }
}

extension EditorSession {
    /// Reads a file being added to this project, copying it in first if it's on a camera or
    /// memory card (shown in Jobs while it copies).
    func bringIn(_ url: URL) async throws -> SourceMedia {
        let name = url.lastPathComponent
        guard MediaFiles.isOnCard(url), packageURL != nil else { return try await MediaFiles.probe(url) }
        copyingMedia[name] = 0
        defer { copyingMedia[name] = nil }
        return try await MediaFiles.probeForProject(url, package: packageURL) { p in
            Task { @MainActor [weak self] in if self?.copyingMedia[name] != nil { self?.copyingMedia[name] = p } }
        }
    }

    /// A source already in the project that is this file: the file itself, or its copy in the
    /// project (a card's file added again).
    func existingSource(for url: URL) -> SourceMedia? {
        let path = url.standardizedFileURL.path
        if let same = project.sources.first(where: { $0.location.path == url.path
            || MediaFiles.url(for: $0, package: packageURL)?.standardizedFileURL.path == path }) { return same }
        guard let package = packageURL, let copy = MediaFiles.existingCopy(of: url, package: package) else { return nil }
        return project.sources.first { $0.location == .collected(relativePath: "media/" + copy.lastPathComponent) }
    }

    // MARK: Files still on a card

    /// Recordings this project uses straight off a camera or card that's connected now.
    func sourcesOnCards(isOnCard: (URL) -> Bool = MediaFiles.isOnCard) -> [(SourceMedia, URL)] {
        project.sources.compactMap { source in
            guard case .referenced = source.location, let url = MediaFiles.url(for: source, package: packageURL),
                  isOnCard(url) else { return nil }
            return (source, url)
        }
    }

    /// Copies every recording that's still on a connected camera or card into the project, so
    /// it keeps playing after the card is out (one undoable step). Runs when a project opens
    /// and when a drive is connected. (`isOnCard` is for tests, which have no card.)
    @discardableResult
    func copySourcesOffCards(isOnCard: @escaping (URL) -> Bool = MediaFiles.isOnCard) -> Task<Void, Never>? {
        guard let package = packageURL else { return nil }
        let waiting = sourcesOnCards(isOnCard: isOnCard).filter { !copyingMedia.keys.contains($0.0.name) }
        guard !waiting.isEmpty else { return nil }
        for (source, _) in waiting { copyingMedia[source.name] = 0 }
        return Task { [weak self] in
            var ops: [EditOperation] = []
            for (source, url) in waiting {
                let name = source.name
                do {
                    let copy = try await MediaFiles.copyIntoProject(url, package: package) { p in
                        Task { @MainActor in if self?.copyingMedia[name] != nil { self?.copyingMedia[name] = p } }
                    }
                    ops.append(.setSourceLocation(source.id, .collected(relativePath: "media/" + copy.lastPathComponent)))
                } catch {
                    self?.lastError = "Couldn't copy \"\(name)\" off the card: \(error.localizedDescription)"
                }
                self?.copyingMedia[name] = nil
            }
            guard let self, !ops.isEmpty, self.packageURL == package else { return }
            self.perform(ops, label: ops.count == 1 ? "Copy \"\(waiting[0].0.name)\" off the card" : "Copy \(ops.count) files off the card")
        }
    }

    // MARK: Missing files

    /// A drive was connected: look for missing files again, and copy any still used off a card.
    func mediaDriveConnected() {
        playback?.update(resolved: resolved, project: project, package: packageURL, playhead: playhead)
        copySourcesOffCards()
    }

    /// Recordings the video uses whose files can't be found.
    var missingSources: [SourceMedia] {
        let used = resolved.usedSources
        return project.sources.filter { !$0.isBlank && used.contains($0.id) && MediaFiles.url(for: $0, package: packageURL) == nil }
    }

    /// The missing message's Locate… button: asks where each missing file is now, then uses
    /// that file (copied in if it's on a card). A file of a quite different length is refused:
    /// it's not the same recording, and the cuts wouldn't line up.
    func locateMissingFiles() {
        for source in missingSources {
            let panel = NSOpenPanel()
            panel.title = "Where is \"\(source.name)\"?"
            panel.message = "Choose \"\(source.name)\" (or a copy of it). It can be anywhere: Sharpee uses it from there."
            panel.prompt = "Use This File"
            panel.allowedContentTypes = MediaFiles.importTypes + [.image]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            Task { await relink(source, to: url) }
        }
    }

    /// Points a recording at a file found again (one undoable step).
    func relink(_ source: SourceMedia, to url: URL) async {
        do {
            let found = try await bringIn(url)
            if source.kind != .image, abs(found.duration - source.duration) > 0.5 {
                lastError = "\"\(url.lastPathComponent)\" is \(Timecode.string(found.duration, decimals: 1)) long, but \"\(source.name)\" was \(Timecode.string(source.duration, decimals: 1)). Choose the same recording."
                return
            }
            perform(.setSourceLocation(source.id, found.location), label: "Locate \"\(source.name)\"")
        } catch {
            lastError = "Couldn't use \"\(url.lastPathComponent)\": \(error.localizedDescription)"
        }
    }
}
