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
        guard let packageURL else { lastError = "Open or create a project first, then paste the image."; return }
        let folder = packageURL.appending(path: "media")
        let at = playhead
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = Self.unusedName(in: folder)
                try png.write(to: url, options: .atomic)
                // Reads the size; then the file is recorded as living inside the project.
                var source = try await MediaFiles.probe(url)
                source.location = .collected(relativePath: "media/" + url.lastPathComponent)
                var scratch = project
                scratch.sources.append(source)
                let ops = [EditOperation.addSource(source)]
                    + layerItemOps(source: source, kind: .image, at: at, length: Self.stillSeconds,
                                   chromaKey: nil, preferred: nil, project: &scratch)
                perform(ops, label: "Paste image")
                // Select the new image (if the edit went through).
                for case .insertItem(_, _, let item) in ops where video.item(item.id) != nil {
                    select(items: [item.id])
                }
            } catch {
                lastError = "Couldn't paste the image: \(error.localizedDescription)"
            }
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

    /// "Pasted image 1.png", or the next number that isn't taken.
    private static func unusedName(in folder: URL) -> URL {
        var n = 1
        while true {
            let url = folder.appending(path: "Pasted image \(n).png")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }
}
