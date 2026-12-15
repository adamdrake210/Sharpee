import AVFoundation
import UniformTypeIdentifiers
import EditorCore

/// Reading facts from media files and finding them on disk.
enum MediaFiles {
    /// File types the import panel and drag-and-drop accept.
    static let importTypes: [UTType] = [.movie, .audio]

    enum ProbeError: LocalizedError {
        case nothingPlayable(String), empty(String)
        var errorDescription: String? {
            switch self {
            case .nothingPlayable(let name): "\"\(name)\" has no video or sound that macOS can play."
            case .empty(let name): "\"\(name)\" is empty (0 bytes): its copy or download never finished. Add the original again."
            }
        }
    }

    /// Opens a file and reads what the project needs to know about it: length, frame rate,
    /// picture size. Nothing is copied: imports are referenced in place (design doc §3.6).
    static func probe(_ url: URL) async throws -> SourceMedia {
        if MediaLibrary.fileSize(url) == 0 { throw ProbeError.empty(url.lastPathComponent) }
        // A still image (a photo, a logo): its size from ImageIO, no length of its own.
        if MediaLibrary.kind(of: url) == .image {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int
            else { throw ProbeError.nothingPlayable(url.lastPathComponent) }
            // EXIF orientations 5–8 are rotated 90°: swap to the size as shown.
            if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
            return SourceMedia(name: url.lastPathComponent,
                               location: .referenced(path: url.path, bookmark: try? url.bookmarkData()),
                               kind: .image, duration: SourceMedia.stillDuration, fps: 30, pixelWidth: w, pixelHeight: h)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        guard video != nil || audio != nil, duration.isFinite, duration > 0 else {
            throw ProbeError.nothingPlayable(url.lastPathComponent)
        }

        var width = 0, height = 0, fps = 30.0
        if let video {
            let (size, transform, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            // iPhone portrait videos are stored sideways with a "rotate 90°" transform, so
            // apply it to get the size as it's shown.
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            width = Int(abs(shown.width).rounded())
            height = Int(abs(shown.height).rounded())
            if rate > 0 { fps = Double(rate) }
        }

        // A bookmark lets us find the file again if it's moved or renamed (design doc §3.6).
        let bookmark = try? url.bookmarkData()
        return SourceMedia(name: url.lastPathComponent,
                           location: .referenced(path: url.path, bookmark: bookmark),
                           kind: video == nil ? .audio : .camera,
                           duration: duration, fps: fps, pixelWidth: width, pixelHeight: height)
    }

    /// Where a source's file is now, or nil if it can't be found (e.g. the drive is unplugged).
    nonisolated static func url(for source: SourceMedia, package: URL?) -> URL? {
        guard !source.isBlank else { return nil }           // no file: black silence
        switch source.location {
        case .referenced(let path, let bookmark):
            if let bookmark {
                var stale = false
                // A bookmark follows its file into the Trash (a deleted library folder), where
                // it can't be opened: then the library copy below is the one to use.
                if let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
                   !isInTrash(url), FileManager.default.fileExists(atPath: url.path) { return url }
            }
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
            // Moved: a file of the same name in the library (it moved drives, or into a subfolder).
            return LibraryIndex.file(named: (path as NSString).lastPathComponent)
        case .collected(let relative), .recorded(let relative):
            guard let package else { return nil }
            let url = package.appending(path: relative)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// Whether a file is in a Trash: ~/.Trash, or a drive's .Trashes folder.
    nonisolated static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}
