import AppKit
import EditorCore

/// ⌘V with an image on the system clipboard (OVL-004): a screenshot taken with ⌃⇧⌘4, an image
/// copied in a browser or Preview, or files copied in Finder. A copied image is saved as a PNG
/// inside the project (`<project>/media/Pasted image N.png`), so there's no file to save first
/// and it travels with the project. Files copied in Finder are used where they are, like a drop.
///
/// ⌘V pastes whichever was copied last: items copied in the app (⌘C on the timeline) or
/// something copied anywhere on the Mac. The app's own copy doesn't touch the system clipboard,
/// so it remembers the clipboard's change count at the time; if that has moved on since,
/// something newer was copied elsewhere.
extension EditorSession {
    /// Whether the system clipboard holds something ⌘V can put on the timeline.
    var clipboardHasMedia: Bool {
        let pb = NSPasteboard.general
        // Finder puts the file's icon on the clipboard too, so files are checked first: copied
        // files that aren't media (a PDF, a folder) mean there's nothing to paste.
        if let urls = Self.copiedFiles(pb) { return !urls.isEmpty }
        return pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Whether the system clipboard was changed after the last ⌘C on items.
    var clipboardIsNewer: Bool {
        ItemClipboard.fragment == nil || NSPasteboard.general.changeCount != ItemClipboard.pasteboardChange
    }

    /// Pastes what's on the system clipboard at the playhead. Returns false if there was nothing usable.
    @discardableResult
    func pasteFromSystemClipboard(_ pb: NSPasteboard = .general) -> Bool {
        if let urls = Self.copiedFiles(pb) {
            guard !urls.isEmpty else { return false }
            dropMedia(urls, .layer(nil, at: playhead))
            return true
        }
        guard let png = Self.pngData(pb) else { return false }
        pasteImage(png)
        return true
    }

    /// Saves PNG data into the project and puts it on an image layer at the playhead, for the
    /// usual still length, small and centred like a dropped image. One undoable edit; the new
    /// image is selected so it can be moved or resized straight away.
    func pasteImage(_ png: Data) {
        let at = playhead
        Task {
            do {
                try await insertImage(png, named: "Pasted image", fileExtension: "png", credit: nil,
                                      at: at, length: Self.stillSeconds, label: "Paste image")
            } catch {
                lastError = "Couldn't paste the image: \(error.localizedDescription)"
            }
        }
    }

    /// Saves image bytes into the project's media folder ("<name>.png", or "<name> 2.png"…
    /// if taken) and puts the image on an image layer at `at`, small and centred, selected.
    /// Pasted images (no credit) and searched ones (with their credit, OVL-009) both come here.
    func insertImage(_ data: Data, named name: String, fileExtension: String, credit: ImageCredit?,
                     at: Double, length: Double, label: String) async throws {
        guard let folder = try mediaFolder() else { return }
        let url = Self.unusedName(in: folder, name: name, fileExtension: fileExtension)
        try data.write(to: url, options: .atomic)
        try await placeProjectFile(url, kind: .image, credit: credit, at: at, length: length, muted: false, label: label)
    }

    /// The project's media folder (made if needed), or nil (with a message) if no project is open.
    func mediaFolder() throws -> URL? {
        guard let packageURL else {
            lastError = "Open or create a project first, then add it."
            return nil
        }
        let folder = packageURL.appending(path: "media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Moves a downloaded file into the project's media folder under a free name.
    func moveIntoMedia(_ temp: URL, named name: String, fileExtension: String) throws -> URL? {
        guard let folder = try mediaFolder() else { return nil }
        let url = Self.unusedName(in: folder, name: name, fileExtension: fileExtension)
        try FileManager.default.moveItem(at: temp, to: url)
        return url
    }

    /// Puts a file that's now inside the project's media folder onto a layer at `at` (an image
    /// small and centred, a video filling the frame), one undoable edit, and selects it.
    /// `muted`: the item's own sound off (B-roll, so the speech carries on). A video or sound
    /// lasts `length` at most, and never longer than its file. `layerKind`: which kind of layer
    /// (see `layerItemOps`).
    func placeProjectFile(_ url: URL, kind: MediaLibrary.Kind, credit: ImageCredit?, at: Double, length: Double,
                          muted: Bool, label: String, layerKind: LayerKind? = nil) async throws {
        // Reads the size (and length); then the file is recorded as living inside the project.
        var source = try await MediaFiles.probe(url)
        source.location = .collected(relativePath: "media/" + url.lastPathComponent)
        source.credit = credit
        let length = kind != .image && source.duration > 0 ? min(length, source.duration) : length
        var scratch = project
        scratch.sources.append(source)
        let ops = [EditOperation.addSource(source)]
            + layerItemOps(source: source, kind: kind, at: at, length: length,
                           chromaKey: nil, preferred: nil, project: &scratch, layerKind: layerKind).map { op in
                guard muted, case .insertItem(let v, let l, var item) = op else { return op }
                item.volume = 0
                return .insertItem(v, l, item)
            }
        perform(ops, label: label)
        // Select the new item (if the edit went through).
        for case .insertItem(_, _, let item) in ops where video.item(item.id) != nil {
            select(items: [item.id])
        }
    }

    /// Media files copied in Finder, or nil if no files were copied.
    private static func copiedFiles(_ pb: NSPasteboard) -> [URL]? {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return nil }
        return urls.filter { MediaLibrary.kind(of: $0) != nil }
    }

    /// The clipboard's image as PNG: as it is if it's already PNG (screenshots are), otherwise
    /// converted (TIFF from Preview, JPEG or WebP from a browser, PDF drawn at its size).
    private static func pngData(_ pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pb),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    /// "<name> 1.png", or the next number that isn't taken. (Pasted images are numbered from
    /// 1; other names are used as they are first, then get " 2", " 3"….)
    static func unusedName(in folder: URL, name: String, fileExtension ext: String) -> URL {
        var n = name == "Pasted image" ? 1 : 0
        while true {
            let file = n == 0 ? "\(name).\(ext)" : "\(name) \(n).\(ext)"
            let url = folder.appending(path: file)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n = n == 0 ? 2 : n + 1
        }
    }
}
