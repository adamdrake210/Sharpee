import AppKit
import AVFoundation
import ImageIO
import Observation
import UniformTypeIdentifiers
import EditorCore

/// One project on the home screen.
nonisolated struct ProjectSummary: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    var name: String
    /// Length of its (long-form) video; nil until read, or when it can't be read.
    var duration: Double?
    /// When project.json was last saved.
    var modified: Date?
    /// The folder isn't there (an unplugged drive, or moved/deleted outside the app).
    var offline = false
    /// A small picture of it, once made (`cache/home-thumbnail.jpg` in the project).
    var thumbnail: URL?
    /// On this Mac, on the drive, or somewhere else.
    var place: ProjectPlace = .elsewhere
    /// Bytes on disk (recordings and all); nil while offline.
    var size: Int64?
    /// "2.3 GB".
    var sizeText: String? { size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } }
    /// Where it is, e.g. "~/Movies/VideoEditor".
    var location: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }

    // For sorting the list view by any column.
    var sortDuration: Double { duration ?? -1 }
    var sortModified: Date { modified ?? .distantPast }
}

/// All the projects the home screen shows: every project in the projects folder, plus
/// projects opened from elsewhere (remembered as recent; offline when their drive is
/// unplugged, design brief §5.1). Details and thumbnails are read in the background.
@MainActor
@Observable
final class ProjectIndex {
    private(set) var projects: [ProjectSummary] = []
    private(set) var loading = false
    @ObservationIgnored private var task: Task<Void, Never>?

    private static let recentsKey = "RecentProjects"
    nonisolated static let thumbnailName = "home-thumbnail.jpg"

    /// Projects opened from outside the projects folder, most recent first.
    static var recents: [String] {
        get { UserDefaults.app.stringArray(forKey: recentsKey) ?? [] }
        set { UserDefaults.app.set(Array(newValue.prefix(50)), forKey: recentsKey) }
    }

    /// Remembers a project that was opened (so it's listed even if it's somewhere else).
    static func noteOpened(_ url: URL) {
        recents = [url.path] + recents.filter { $0 != url.path }
    }

    /// Looks for projects again and reads their details.
    func refresh() {
        task?.cancel()
        loading = true
        let folders = Folders(computer: ProjectPlaces.computerFolder,
                              drive: ProjectPlaces.driveConnected ? ProjectPlaces.driveFolder : nil,
                              knownOnDrive: ProjectPlaces.knownDriveProjects)
        let recents = Self.recents
        task = Task { [weak self] in
            let (found, onDrive) = await Self.scan(folders, recents: recents)
            guard !Task.isCancelled else { return }
            // Remembered, so they're still listed (offline) when the drive is unplugged.
            if folders.drive != nil { ProjectPlaces.knownDriveProjects = onDrive }
            self?.projects = found
            self?.loading = false
            // Thumbnails last: they need the media files.
            for project in found where project.thumbnail == nil && !project.offline {
                guard !Task.isCancelled else { return }
                if let thumb = await Self.makeThumbnail(project.url) {
                    self?.setThumbnail(thumb, for: project.url)
                }
            }
        }
    }

    private func setThumbnail(_ thumb: URL, for url: URL) {
        guard let i = projects.firstIndex(where: { $0.url == url }) else { return }
        projects[i].thumbnail = thumb
    }

    // MARK: Reading (in the background)

    /// Where to look: the projects folder on the Mac, the one on the drive (nil when it's
    /// unplugged or not set), and the projects last seen on the drive.
    nonisolated struct Folders: Sendable {
        let computer: URL
        let drive: URL?
        let knownOnDrive: [String]
    }

    /// The projects, and the paths of those now on the drive.
    @concurrent
    private static func scan(_ folders: Folders, recents: [String]) async -> ([ProjectSummary], [String]) {
        let fm = FileManager.default
        func projects(in folder: URL?) -> [URL] {
            guard let folder, let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
            return items.filter { $0.pathExtension == ProjectStore.fileExtension }
        }
        let onDrive = projects(in: folders.drive)
        var urls = projects(in: folders.computer) + onDrive
        // Unplugged: the drive's projects as last seen (offline). Then projects opened from elsewhere.
        let others = (folders.drive == nil ? folders.knownOnDrive : []) + recents
        for path in others where !urls.contains(where: { $0.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path }) {
            urls.append(URL(fileURLWithPath: path))
        }
        let summaries = urls.map { url in
            let name = url.deletingPathExtension().lastPathComponent
            let place = ProjectPlaces.place(of: url)
            guard fm.fileExists(atPath: url.path) else { return ProjectSummary(url: url, name: name, offline: true, place: place) }
            let json = url.appending(path: "project.json")
            let modified = (try? fm.attributesOfItem(atPath: json.path))?[.modificationDate] as? Date
            var summary = ProjectSummary(url: url, name: name, modified: modified, place: place, size: ProjectPlaces.size(of: url))
            if let project = try? ProjectStore.load(from: url), let video = project.videos.first {
                summary.duration = ResolvedVideo(project: project, video: video).duration
            }
            let thumb = url.appending(path: "cache/\(thumbnailName)")
            if fm.fileExists(atPath: thumb.path) { summary.thumbnail = thumb }
            return summary
        }
        return (summaries, onDrive.map(\.path))
    }

    /// A frame from the start of the project's video (its first recording, a second or two
    /// in), saved in the project's cache. Nil if there's no picture to take.
    @concurrent
    static func makeThumbnail(_ package: URL) async -> URL? {
        guard let project = try? ProjectStore.load(from: package), let video = project.videos.first else { return nil }
        for segment in video.spine {
            guard let source = project.source(segment.source), !source.isBlank, source.kind != .audio,
                  let file = MediaFiles.url(for: source, package: package) else { continue }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true       // phone videos the right way up
            generator.maximumSize = CGSize(width: 480, height: 480)
            let t = segment.range.start + min(2, segment.range.duration / 3)
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
            let cache = package.appending(path: "cache")
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let out = cache.appending(path: thumbnailName)
            guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? out : nil
        }
        return nil
    }

    // MARK: Changing projects

    /// A copy next to it, "<name> copy".
    func duplicate(_ project: ProjectSummary) throws {
        let folder = project.url.deletingLastPathComponent()
        var n = 1
        var target: URL
        repeat {
            target = folder.appending(path: "\(project.name) copy\(n == 1 ? "" : " \(n)").\(ProjectStore.fileExtension)")
            n += 1
        } while FileManager.default.fileExists(atPath: target.path)
        try FileManager.default.copyItem(at: project.url, to: target)
        if var p = try? ProjectStore.load(from: target) {
            p.name = target.deletingPathExtension().lastPathComponent
            try? ProjectStore.save(p, to: target)
        }
        refresh()
    }

    /// Moves the project folder to the Trash (recordings it only refers to aren't touched).
    func moveToTrash(_ project: ProjectSummary) throws {
        try FileManager.default.trashItem(at: project.url, resultingItemURL: nil)
        forget(project)
    }

    /// Takes a project from somewhere else off the list (the folder isn't touched).
    func forget(_ project: ProjectSummary) {
        Self.recents = Self.recents.filter { $0 != project.url.path }
        ProjectPlaces.knownDriveProjects = ProjectPlaces.knownDriveProjects.filter { $0 != project.url.path }
        projects.removeAll { $0.url == project.url }
    }
}
