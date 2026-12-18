import AppKit
import AVFoundation
import UniformTypeIdentifiers
import Observation

/// The media library shared by every project (LIB-001, LIB-003, LIB-007, LIB-008): intros,
/// outros, overlays, photos, sounds and music that get reused across videos.
///
/// It's simply a folder (default `~/Movies/VideoEditor/Library`, changeable in Settings).
/// Whatever is in the folder, including subfolders, is in the library, so files can be added
/// in Finder too; the folder is watched and the list updates by itself. Adding files from the
/// app copies them into the folder. Projects reference library files in place, like any
/// other import.
@MainActor @Observable
final class MediaLibrary {
    static let shared = MediaLibrary()

    nonisolated enum Kind: String, CaseIterable, Sendable {
        case video, image, audio
        var title: String {
            switch self {
            case .video: "Videos"
            case .image: "Images"
            case .audio: "Sounds & music"
            }
        }
        var symbol: String {
            switch self {
            case .video: "film"
            case .image: "photo"
            case .audio: "music.note"
            }
        }
    }

    struct Entry: Identifiable, Hashable {
        let url: URL
        let kind: Kind
        /// 0 bytes: a copy or download that never finished. Shown with a warning, not usable.
        var isEmpty = false
        /// When it came into the library folder (the grid shows the newest first).
        var added = Date.distantPast
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    /// Everything in the library, sorted by name.
    private(set) var entries: [Entry] = []
    /// Small preview frames, filled in as they're made.
    private(set) var thumbnails: [URL: NSImage] = [:]
    /// "0:06", "1920×1080" … filled in as files are read.
    private(set) var details: [URL: String] = [:]

    // MARK: The folder

    /// (`nonisolated`: it only reads a setting, and finding moved files asks for it off the main thread.)
    nonisolated static var folder: URL {
        if let path = UserDefaults.app.string(forKey: "libraryFolder") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/VideoEditor/Library")
    }

    /// Whether a file is in the library folder.
    static func contains(_ path: String) -> Bool {
        path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    static func setFolder(_ url: URL) {
        UserDefaults.app.set(url.path, forKey: "libraryFolder")
        shared.startWatching()
    }

    private var watcher: DispatchSourceFileSystemObject?

    private init() {
        startWatching()
    }

    /// Creates the folder if needed, lists it, and re-lists it whenever something in it changes.
    private func startWatching() {
        watcher?.cancel()
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        rescan()
        // A kernel event when the folder's contents change (a file added, removed or renamed).
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.rescan() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Lists the folder (and its subfolders).
    func rescan() {
        let keys: [URLResourceKey] = [.contentTypeKey, .isRegularFileKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey]
        guard let walker = FileManager.default.enumerator(at: Self.folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        var found: [Entry] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let kind = Self.kind(of: values.contentType) else { continue }
            found.append(Entry(url: url, kind: kind, isEmpty: values.fileSize == 0,
                               added: values.addedToDirectoryDate ?? values.creationDate ?? .distantPast))
        }
        entries = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        LibraryIndex.forget()      // the folder changed: list it again on the next search
        for e in entries where thumbnails[e.url] == nil && details[e.url] == nil && !e.isEmpty { load(e) }
    }

    nonisolated static func kind(of type: UTType?) -> Kind? {
        guard let type else { return nil }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    nonisolated static func kind(of url: URL) -> Kind? {
        kind(of: (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType)
    }

    // MARK: Adding and removing

    enum AddError: LocalizedError {
        case empty(String), copyFailed(String)
        var errorDescription: String? {
            switch self {
            case .empty(let name):
                "\"\(name)\" is empty (0 bytes), so there's nothing to add. If it's still downloading or "
                    + "syncing from iCloud, wait for it to finish, then add it again."
            case .copyFailed(let name):
                "\"\(name)\" didn't copy into the library completely. Try adding it again."
            }
        }
    }

    /// Copies files into the library folder (the originals stay where they are). A name
    /// that's taken gets " 2", " 3"… Empty files are refused, and a copy that comes out a
    /// different size from the original is removed again.
    func add(_ urls: [URL]) throws {
        let fm = FileManager.default
        defer { rescan() }
        for url in urls where Self.kind(of: url) != nil {
            let size = Self.fileSize(url)
            guard size > 0 else { throw AddError.empty(url.lastPathComponent) }
            let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            var target = Self.folder.appending(path: url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: target.path) {
                target = Self.folder.appending(path: "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
                n += 1
            }
            try fm.copyItem(at: url, to: target)
            guard Self.fileSize(target) == size else {
                try? fm.removeItem(at: target)
                throw AddError.copyFailed(url.lastPathComponent)
            }
        }
    }

    nonisolated static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// Moves a file to the Trash (projects that use it will show it as missing).
    func moveToTrash(_ entry: Entry) throws {
        try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
        rescan()
    }

    // MARK: Thumbnails and details

    private func load(_ entry: Entry) {
        let url = entry.url
        switch entry.kind {
        case .image:
            // ImageIO makes a small thumbnail without decoding the whole photo.
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options) {
                thumbnails[url] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                    details[url] = "\(w)×\(h)"
                }
            }
        case .video, .audio:
            Task {
                let asset = AVURLAsset(url: url)
                let seconds = (try? await asset.load(.duration).seconds) ?? 0
                details[url] = Self.duration(seconds)
                guard entry.kind == .video else { return }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 320, height: 180)   // sharp in the library grid
                // A frame a little way in: first frames are often black.
                let at = CMTime(seconds: min(1, seconds / 2), preferredTimescale: 600)
                if let (cg, _) = try? await generator.image(at: at) {
                    thumbnails[url] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
        }
    }

    static func duration(_ s: Double) -> String {
        let total = Int(s.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Finds a file in the library folder by its name, for a project or combo whose file was moved
/// (e.g. the library moved to another drive, or a file went into a subfolder): the saved path
/// no longer exists, and a bookmark can't follow a file that was copied to another drive.
/// The folder is listed once and kept; it's listed again when the library sees a change, or
/// when a search misses and the list is a few seconds old (a subfolder's changes aren't watched).
nonisolated enum LibraryIndex {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var byName: [String: URL]?   // lowercased file name → file
    nonisolated(unsafe) private static var listedFolder: URL?
    nonisolated(unsafe) private static var listedAt = Date.distantPast

    /// The library file with this file name (any case), or nil. With the same name in two
    /// places, the one nearest the top of the library wins.
    static func file(named name: String) -> URL? {
        let key = name.lowercased()
        lock.lock(); defer { lock.unlock() }
        let folder = MediaLibrary.folder.standardizedFileURL
        let stale = byName == nil || listedFolder != folder
        if stale || (byName?[key] == nil && Date().timeIntervalSince(listedAt) > 3) { list(folder) }
        guard let url = byName?[key], FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Lists the folder again on the next search.
    static func forget() {
        lock.lock(); byName = nil; lock.unlock()
    }

    /// (The caller holds the lock.)
    private static func list(_ folder: URL) {
        var found: [String: URL] = [:]
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let key = url.lastPathComponent.lowercased()
            if let other = found[key], other.pathComponents.count <= url.pathComponents.count { continue }
            found[key] = url
        }
        byName = found
        listedFolder = folder
        listedAt = Date()
    }
}
