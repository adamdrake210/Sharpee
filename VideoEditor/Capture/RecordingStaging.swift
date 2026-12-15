import Foundation
import EditorCore

/// Takes are always recorded onto this Mac's own disk. A project on an external drive gets its
/// takes written to a folder on the Mac first (`<computer projects folder>/.Recording/<project
/// id>/`) and moved into its `recordings` folder when the take stops. A drive that's slow,
/// plugged in through a monitor or a hub, or pulled out can't cost pictures that way.
nonisolated enum RecordingStaging {
    /// True when `url` is on this Mac's own disk (or it can't tell).
    static func isOnComputer(_ url: URL) -> Bool {
        // (The project folder itself may not exist yet: ask about the nearest folder that does.)
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        return (try? probe.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal ?? true
    }

    /// Where a project's takes are written while recording, when the project isn't on the Mac.
    static func folder(for project: ProjectID, computerFolder: URL) -> URL {
        computerFolder.appending(path: ".Recording/\(project.uuid.uuidString)")
    }

    /// Moves recorded files into the project's recordings folder (off the main thread: across
    /// disks it's a copy). Returns their new places, in the same order.
    static func moveIntoProject(_ files: [URL], recordings: URL) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
            var moved: [URL] = []
            for file in files {
                let target = recordings.appending(path: file.lastPathComponent)
                if file.standardizedFileURL.path != target.standardizedFileURL.path {
                    try? FileManager.default.removeItem(at: target)
                    try FileManager.default.moveItem(at: file, to: target)
                }
                moved.append(target)
            }
            if let folder = files.first?.deletingLastPathComponent(),
               (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
            return moved
        }.value
    }

    /// Files left in a project's recording folder on the Mac (the app stopped mid-take): moved
    /// into the project, where the interrupted-take question finds them.
    static func collectLeftovers(for project: ProjectID, computerFolder: URL, recordings: URL) {
        let folder = folder(for: project, computerFolder: computerFolder)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              !files.isEmpty else { return }
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        for file in files {
            let target = recordings.appending(path: file.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            try? FileManager.default.moveItem(at: file, to: target)
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
