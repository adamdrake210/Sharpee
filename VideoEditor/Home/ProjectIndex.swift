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
        get { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(50)), forKey: recentsKey) }
    }

    /// Remembers a project that was opened (so it's listed even if it's somewhere else).
    static func noteOpened(_ url: URL) {
        recents = [url.path] + recents.filter { $0 != url.path }
    }

    /// Looks for projects again and reads their details.
    func refresh() {
        task?.cancel()
        loading = true
        let folder = AppState.projectsFolder
        let recents = Self.recents
        task = Task { [weak self] in
            let found = await Self.scan(folder: folder, recents: recents)
            guard !Task.isCancelled else { return }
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

    @concurrent
    private static func scan(folder: URL, recents: [String]) async -> [ProjectSummary] {
        let fm = FileManager.default
        var urls: [URL] = []
        if let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            urls = items.filter { $0.pathExtension == ProjectStore.fileExtension }
        }
        for path in recents where !urls.contains(where: { $0.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path }) {
            urls.append(URL(fileURLWithPath: path))
        }
        return urls.map { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard fm.fileExists(atPath: url.path) else { return ProjectSummary(url: url, name: name, offline: true) }
            let json = url.appending(path: "project.json")
            let modified = (try? fm.attributesOfItem(atPath: json.path))?[.modificationDate] as? Date
            var summary = ProjectSummary(url: url, name: name, modified: modified)
            if let project = try? ProjectStore.load(from: url), let video = project.videos.first {
                summary.duration = ResolvedVideo(project: project, video: video).duration
            }
            let thumb = url.appending(path: "cache/\(thumbnailName)")
            if fm.fileExists(atPath: thumb.path) { summary.thumbnail = thumb }
            return summary
        }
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

    /// Renames the project folder (and the project's own name). Returns the new location.
    func rename(_ project: ProjectSummary, to newName: String) throws -> URL {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty else { return project.url }
        let target = project.url.deletingLastPathComponent().appending(path: clean + "." + ProjectStore.fileExtension)
        guard target != project.url else { return project.url }
        if FileManager.default.fileExists(atPath: target.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "There's already a project called \"\(clean)\"."])
        }
        try FileManager.default.moveItem(at: project.url, to: target)
        if var p = try? ProjectStore.load(from: target) {
            p.name = clean
            try? ProjectStore.save(p, to: target)
        }
        Self.recents = Self.recents.map { $0 == project.url.path ? target.path : $0 }
        refresh()
        return target
    }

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
        projects.removeAll { $0.url == project.url }
    }
}
