import Foundation
import EditorCore

/// A move in progress (the sheet shows its name, where it's going and how far it's got).
struct ProjectMove: Equatable {
    let name: String
    let to: ProjectPlace
    /// Bytes to copy, for "3.2 GB of 9.6 GB".
    let total: Int64
    var progress = 0.0
    /// What it's doing now, e.g. "Copying files it uses from the drive".
    var step = "Copying"
}

/// Moving a whole project between this Mac and the external drive (home screen ▸ right-click,
/// or File ▸ Move Project to…). Record and edit on the Mac; move to the drive when it's done.
extension AppState {
    /// Where `place` is, or why the project can't go there now.
    func destination(for place: ProjectPlace) -> Result<URL, MoveRefusal> {
        switch place {
        case .computer: return .success(ProjectPlaces.computerFolder)
        case .elsewhere: return .failure(.nowhere)
        case .drive:
            guard let folder = ProjectPlaces.driveFolder else { return .failure(.noDriveFolder) }
            guard ProjectPlaces.driveConnected else { return .failure(.driveUnplugged(folder.deletingLastPathComponent().lastPathComponent)) }
            return .success(folder)
        }
    }

    enum MoveRefusal: Error {
        case nowhere, noDriveFolder, driveUnplugged(String)
        var message: String {
            switch self {
            case .nowhere: "There's nowhere to move it."
            case .noDriveFolder: "Choose the projects folder on your drive first: Sharpee ▸ Settings ▸ General ▸ Projects."
            case .driveUnplugged(let name): "\"\(name)\" isn't plugged in."
            }
        }
    }

    /// Moves the project at `url` to the computer or the drive. An open project closes while
    /// it moves and opens again from its new place (its undo history starts afresh). Moving to
    /// the computer also copies in any files it uses straight from the drive.
    func moveProject(at url: URL, to place: ProjectPlace) {
        guard moving == nil else { return }
        let folder: URL
        switch destination(for: place) {
        case .success(let f): folder = f
        case .failure(let refusal): moveError = refusal.message; return
        }
        guard ProjectPlaces.place(of: url) != place else { return }
        let wasOpen = isOpen(url)
        if wasOpen {
            guard canLeaveProject() else { return }
            if let busy = session.busyWithFiles {
                moveError = "The project can't move while \(busy) is running. Try again when it's finished (see Jobs)."
                return
            }
            if session.recorder.phase != .idle && session.recorder.phase != .previewing {
                moveError = "The project can't move while you're recording."
                return
            }
            session.recorder.close()
            closeProject()
        }
        let name = url.deletingPathExtension().lastPathComponent
        moving = ProjectMove(name: name, to: place, total: ProjectPlaces.size(of: url))
        moveTask = Task {
            do {
                let moved = try await ProjectMover.move(url, to: folder) { p in
                    Task { @MainActor [weak self] in self?.moving?.progress = p }
                }
                ProjectIndex.recents = ProjectIndex.recents.map { $0 == url.path ? moved.path : $0 }
                if place == .computer {
                    moving?.step = "Copying files it uses from the drive"
                    moving?.progress = 0
                    try await ProjectMover.bringInDriveFiles(moved, progress: { p in
                        Task { @MainActor [weak self] in self?.moving?.progress = p }
                    })
                }
                moving = nil
                if wasOpen { open(moved) }
            } catch {
                moving = nil
                if !(error is CancellationError) {
                    moveError = "\"\(name)\" wasn't moved: \(error.localizedDescription)"
                }
                // Still where it was (a failed or cancelled copy leaves nothing behind).
                if wasOpen, FileManager.default.fileExists(atPath: url.path) { open(url) }
            }
            moveTask = nil
        }
    }

    /// The progress sheet's Cancel: the copy stops and the project stays where it was.
    func cancelMove() { moveTask?.cancel() }

    /// File ▸ Move Project to Computer / to Drive, for the open project.
    func moveOpenProject(to place: ProjectPlace) {
        guard let url = session.packageURL else { return }
        moveProject(at: url, to: place)
    }

    /// Where the open project is (nil for the sample).
    var openProjectPlace: ProjectPlace? { session.packageURL.map(ProjectPlaces.place(of:)) }
}
