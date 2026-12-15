import Foundation
import EditorCore

/// Where a project lives: in the projects folder on this Mac, in the projects folder on the
/// external drive (Settings ▸ General), or somewhere else that was opened.
nonisolated enum ProjectPlace: String, Sendable, Hashable {
    case computer, drive, elsewhere

    /// For the home screen: "Computer", "Drive", "Elsewhere".
    var label: String {
        switch self {
        case .computer: "Computer"
        case .drive: "Drive"
        case .elsewhere: "Elsewhere"
        }
    }
    var symbol: String {
        switch self {
        case .computer: "laptopcomputer"
        case .drive: "externaldrive"
        case .elsewhere: "folder"
        }
    }
}

/// The two projects folders, and which projects are on the drive.
nonisolated enum ProjectPlaces {
    static let driveFolderKey = "driveProjectsFolder"
    private static let knownDriveKey = "DriveProjects"

    /// New projects, and recording, go here: on this Mac.
    static var computerFolder: URL { AppState.projectsFolder }

    /// The projects folder on the external drive; nil until one is chosen in Settings.
    static var driveFolder: URL? {
        guard let path = UserDefaults.app.string(forKey: driveFolderKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    /// The drive is plugged in: the folder's disk is there (the folder is made when needed).
    static var driveConnected: Bool {
        guard let folder = driveFolder else { return false }
        return FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path)
    }

    static func folder(for place: ProjectPlace) -> URL? {
        switch place {
        case .computer: computerFolder
        case .drive: driveFolder
        case .elsewhere: nil
        }
    }

    /// Which folder the project is in.
    static func place(of package: URL) -> ProjectPlace {
        let parent = package.deletingLastPathComponent().standardizedFileURL.path
        if parent == computerFolder.standardizedFileURL.path { return .computer }
        if let drive = driveFolder, parent == drive.standardizedFileURL.path { return .drive }
        return .elsewhere
    }

    /// Projects seen on the drive, so they're still listed (as offline) once it's unplugged.
    static var knownDriveProjects: [String] {
        get { UserDefaults.app.stringArray(forKey: knownDriveKey) ?? [] }
        set { UserDefaults.app.set(newValue, forKey: knownDriveKey) }
    }

    /// Bytes the project takes on disk (its recordings, media and cache).
    static func size(of package: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

/// Moves a whole project (its folder: project, recordings, media, cache) to another folder,
/// usually between this Mac and the external drive. Copies every file (in 8 MB pieces, so the
/// progress moves), checks each arrived whole, and only then moves the original to the Bin.
/// The copy is made under a temporary name, so a cancelled or failed move never leaves a
/// half project that looks like a real one.
nonisolated enum ProjectMover {
    enum Failure: LocalizedError {
        case alreadyThere(String)
        case notEnoughSpace(needed: Int64, free: Int64)
        case incomplete(String)

        var errorDescription: String? {
            switch self {
            case .alreadyThere(let name): "There's already a project called \"\(name)\" there."
            case .notEnoughSpace(let needed, let free):
                "Not enough space: it needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)), and there's \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free."
            case .incomplete(let file): "\"\(file)\" didn't copy completely, so the project wasn't moved."
            }
        }
    }

    /// Everything in a project folder: its files (path inside it, and size) and subfolders.
    static func contents(of package: URL) throws -> (files: [(relative: String, size: Int64)], folders: [String]) {
        var files: [(relative: String, size: Int64)] = []
        var folders: [String] = []
        let base = package.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) else { return ([], []) }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            if values.isDirectory == true { folders.append(relative) } else { files.append((relative, Int64(values.fileSize ?? 0))) }
        }
        return (files, folders)
    }

    /// Moves `package` into `folder`; returns where it is now. `progress` gets 0…1.
    static func move(_ package: URL, to folder: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let target = folder.appending(path: package.lastPathComponent)
            guard !fm.fileExists(atPath: target.path) else {
                throw Failure.alreadyThere(package.deletingPathExtension().lastPathComponent)
            }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            let (files, folders) = try contents(of: package)
            let total = files.reduce(0) { $0 + $1.size }
            if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
               free < total + 500_000_000 {
                throw Failure.notEnoughSpace(needed: total, free: free)
            }

            // Copy under a temporary name.
            let temp = folder.appending(path: package.deletingPathExtension().lastPathComponent + ".moving")
            try? fm.removeItem(at: temp)
            do {
                try fm.createDirectory(at: temp, withIntermediateDirectories: true)
                for sub in folders { try fm.createDirectory(at: temp.appending(path: sub), withIntermediateDirectories: true) }
                var done: Int64 = 0
                for file in files {
                    let from = package.appending(path: file.relative), to = temp.appending(path: file.relative)
                    fm.createFile(atPath: to.path, contents: nil)
                    let input = try FileHandle(forReadingFrom: from)
                    let output = try FileHandle(forWritingTo: to)
                    defer { try? input.close(); try? output.close() }
                    while let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty {
                        try Task.checkCancellation()
                        try output.write(contentsOf: chunk)
                        done += Int64(chunk.count)
                        progress(Double(done) / Double(max(1, total)))
                    }
                    try output.synchronize()
                    // Arrived whole?
                    let copied = (try? fm.attributesOfItem(atPath: to.path)[.size] as? Int64) ?? -1
                    guard copied == file.size else { throw Failure.incomplete(file.relative) }
                }
                try fm.moveItem(at: temp, to: target)
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            // The original goes to the Bin (it can be put back from there). (Not while testing:
            // test projects would pile up in the real Bin.)
            if AppState.isRunningTests { try fm.removeItem(at: package) } else { try fm.trashItem(at: package, resultingItemURL: nil) }
            progress(1)
            return target
        }.value
    }

    /// Files the project uses straight from an external drive (not inside the project) are
    /// copied into its `media` folder, so it works with the drive unplugged. One undoable
    /// step in the project's history. Returns how many files were copied.
    @MainActor @discardableResult
    static func bringInDriveFiles(_ package: URL, isOnDrive: (URL) -> Bool = { !RecordingStaging.isOnComputer($0) },
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Int {
        let project = try ProjectStore.load(from: package)
        let outside = project.sources.compactMap { source -> (SourceMedia, URL)? in
            guard case .referenced = source.location, let url = MediaFiles.url(for: source, package: package),
                  isOnDrive(url) else { return nil }
            return (source, url)
        }
        guard !outside.isEmpty else { return 0 }
        var ops: [EditOperation] = []
        for (i, (source, url)) in outside.enumerated() {
            let copy = try await MediaFiles.copyIntoProject(url, package: package) { p in
                progress((Double(i) + p) / Double(outside.count))
            }
            ops.append(.setSourceLocation(source.id, .collected(relativePath: "media/" + copy.lastPathComponent)))
        }
        let editor = Editor(project: project)
        let tx = try editor.apply(ops, label: ops.count == 1 ? "Copy \"\(outside[0].0.name)\" in from the drive" : "Copy \(ops.count) files in from the drive")
        try ProjectStore.save(editor.project, to: package)
        try? ProjectStore.appendToLog(tx, in: package)
        return ops.count
    }
}
