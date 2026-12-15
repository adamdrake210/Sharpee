import AppKit
import Observation
import UniformTypeIdentifiers
import EditorCore

/// Which project is open, and opening, creating and importing. One window, one project
/// for now.
@MainActor
@Observable
final class AppState {
    private(set) var session: EditorSession
    /// True while a file is being read on import (the preview shows a spinner).
    private(set) var importing = false
    /// The home screen (all projects) is showing instead of the editor.
    var showingHome = false
    /// The "New Project" name prompt is showing.
    var namingNewProject = false
    /// A project being moved between this Mac and the drive (the progress sheet shows it).
    var moving: ProjectMove?
    @ObservationIgnored var moveTask: Task<Void, Never>?
    /// Why the last move didn't happen (an alert over the home screen or the editor).
    var moveError: String?

    /// New projects go here by default (design doc §3.1; a setting later, PROJ-004).
    /// (`-projectsFolder <path>` overrides it, for testing.)
    nonisolated static var projectsFolder: URL {
        UserDefaults.app.string(forKey: "projectsFolder").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? URL.moviesDirectory.appending(path: "VideoEditor")
    }
    private static let lastProjectKey = "LastProjectPath"

    /// True when the app was started to run its unit tests (VideoEditorTests): then it opens
    /// nothing and starts no agent server, so the tests can't touch real projects.
    nonisolated static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        if Self.isRunningTests { session = EditorSession.sample(); return }
        // Reopen the last project, or show the sample from the mockups.
        if let path = UserDefaults.app.string(forKey: Self.lastProjectKey),
           let project = try? ProjectStore.load(from: URL(fileURLWithPath: path)) {
            session = EditorSession(project: project, package: URL(fileURLWithPath: path))
            session.reattachTakeCompanions()
            session.copySourcesOffCards()
        } else {
            session = EditorSession.sample()
        }
        // A drive connected (a camera, a card, an external disk): files that were missing may
        // be back, and anything still used straight off a card is copied in.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session.mediaDriveConnected() }
        }
        // The agent API (AI-002): agents edit whichever project is open.
        AgentServer.shared.app = self
        AgentServer.shared.start()
    }

    /// True when a real (saved) project is open rather than the sample.
    var hasRealProject: Bool { session.packageURL != nil }

    /// Whether the project at `url` is the open one.
    func isOpen(_ url: URL) -> Bool { session.isProject(at: url) }

    /// False (with an alert saying why) when the open project can't be left yet: while it's
    /// exporting, since opening another project would stop the export.
    func canLeaveProject() -> Bool {
        // A take running in a project that's left would carry on recording in the background.
        guard !session.recorder.isRecording else {
            session.lastError = "You're recording. Stop the take first (⇧⌘R), then open another project."
            return false
        }
        guard !session.exportJob.isRunning else {
            session.lastError = "An export is running. Wait for it to finish (or cancel it in Jobs) before opening another project."
            return false
        }
        return true
    }

    /// The house button: shows every project. The open project stays open underneath (with
    /// its undo history), so coming back to it carries on where you were.
    func goHome() {
        session.playback?.pause()
        session.commandBarShown = false
        // Its picture on the home screen is made again, in case the start of the video changed.
        if let package = session.packageURL {
            try? FileManager.default.removeItem(at: package.appending(path: "cache/\(ProjectIndex.thumbnailName)"))
        }
        showingHome = true
    }

    /// Renames a project: its folder ("<name>.vedproj") and the name inside it. The open
    /// project can be renamed too; it stays open, with its undo history. Returns the new place.
    @discardableResult
    func renameProject(at url: URL, to newName: String) throws -> URL {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty else { return url }
        let isOpen = isOpen(url)
        if isOpen, let busy = session.busyWithFiles {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The project can't be renamed while \(busy) is running. Try again when it's finished (see Jobs)."])
        }
        let target = url.deletingLastPathComponent().appending(path: clean + "." + ProjectStore.fileExtension)
        if target.standardizedFileURL.path != url.standardizedFileURL.path {
            // (A change of capitals only is a move to the same folder name on macOS.)
            if FileManager.default.fileExists(atPath: target.path), target.path.lowercased() != url.path.lowercased() {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "There's already a project called \"\(clean)\"."])
            }
            if target.path.lowercased() == url.path.lowercased() {
                // Only capitals change: the disk sees the same name, so go via a temporary one.
                let temp = url.deletingLastPathComponent().appending(path: UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: temp)
                try FileManager.default.moveItem(at: temp, to: target)
            } else {
                try FileManager.default.moveItem(at: url, to: target)
            }
        }
        if isOpen {
            session.projectMoved(to: target, name: clean)
            UserDefaults.app.set(target.path, forKey: Self.lastProjectKey)
        } else if var project = try? ProjectStore.load(from: target) {
            project.name = clean
            try? ProjectStore.save(project, to: target)
        }
        ProjectIndex.recents = ProjectIndex.recents.map { $0 == url.path ? target.path : $0 }
        return target
    }

    /// After the open project was moved to the Trash: nothing real is open any more.
    func closeProject() {
        UserDefaults.app.removeObject(forKey: Self.lastProjectKey)
        session.close()
        session = EditorSession.sample()
        showingHome = true
    }

    // MARK: Menu actions

    /// File ▸ New Project… (⌘N) and Home ▸ New Project: an empty project with this name, opened
    /// straight away (then drop videos in, Add Video…, or record).
    func newEmptyProject(named name: String) {
        guard canLeaveProject() else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        let project = Project.empty(name: clean.isEmpty ? "Untitled Project" : clean)
        do {
            let package = try Self.newPackageURL(named: project.name)
            try ProjectStore.save(project, to: package)
            show(EditorSession(project: project, package: package))
        } catch {
            session.lastError = "Couldn't make the project: \(error.localizedDescription)"
        }
    }

    /// "Untitled Project", or "Untitled Project 2" etc. if that's taken.
    var suggestedProjectName: String {
        var n = 1
        while true {
            let name = n == 1 ? "Untitled Project" : "Untitled Project \(n)"
            let url = Self.projectsFolder.appending(path: name + "." + ProjectStore.fileExtension)
            if !FileManager.default.fileExists(atPath: url.path) { return name }
            n += 1
        }
    }

    /// File ▸ New Project from Video… (⌥⌘N): pick recordings; a new project is made around them.
    func newProjectFromVideo() {
        guard canLeaveProject(), let urls = chooseMedia(multiple: true), !urls.isEmpty else { return }
        Task { await createProject(from: urls) }
    }

    /// File ▸ Add Video… (⌘I): add recordings to the end of the current project. With the
    /// sample open, this makes a new project instead.
    func addVideo() {
        guard let urls = chooseMedia(multiple: true), !urls.isEmpty else { return }
        Task { await add(urls) }
    }

    /// Files dropped on the window.
    func add(_ urls: [URL]) async {
        guard hasRealProject else { await createProject(from: urls); return }
        importing = true
        defer { importing = false }
        var ops: [EditOperation] = []
        for url in urls {
            do { ops.append(.appendMedia(session.videoID, try await session.bringIn(url))) }
            catch { session.lastError = error.localizedDescription }
        }
        guard !ops.isEmpty else { return }
        let names = urls.count == 1 ? "\"\(urls[0].lastPathComponent)\"" : "\(urls.count) recordings"
        session.perform(ops, label: "Add \(names)")
    }

    /// File ▸ Open Project… (⇧⌘O)
    func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Project"
        panel.allowedContentTypes = [.folder, .package]
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = Self.projectsFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ package: URL) {
        // Already open: just show it (reloading it would lose its undo history).
        if isOpen(package) { showingHome = false; return }
        guard canLeaveProject() else { return }
        do {
            let project = try ProjectStore.load(from: package)
            show(EditorSession(project: project, package: package))
        } catch {
            session.lastError = "Couldn't open \"\(package.lastPathComponent)\": \(error.localizedDescription)"
        }
    }

    /// File ▸ Open Sample Project
    func openSample() {
        guard canLeaveProject() else { return }
        UserDefaults.app.removeObject(forKey: Self.lastProjectKey)
        show(EditorSession.sample())
    }

    // MARK: Helpers

    func createProject(from urls: [URL]) async {
        guard canLeaveProject() else { return }
        importing = true
        defer { importing = false }
        var project = Project.empty(name: urls[0].deletingPathExtension().lastPathComponent)
        do {
            // (The package first: files on a camera card are copied into it.)
            let package = try Self.newPackageURL(named: project.name)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            do {
                for url in urls {
                    try project.apply(.appendMedia(project.videos[0].id, try await MediaFiles.probeForProject(url, package: package)))
                }
            } catch {
                try? FileManager.default.removeItem(at: package)
                throw error
            }
            try ProjectStore.save(project, to: package)
            show(EditorSession(project: project, package: package))
        } catch {
            session.lastError = error.localizedDescription
        }
    }

    private func show(_ newSession: EditorSession) {
        session.close()               // stops its playback and background jobs
        session = newSession
        session.reattachTakeCompanions()
        session.copySourcesOffCards()           // anything still used straight off a camera card
        showingHome = false
        if let url = newSession.packageURL, !Self.isRunningTests {
            UserDefaults.app.set(url.path, forKey: Self.lastProjectKey)
            ProjectIndex.noteOpened(url)
        }
    }

    private func chooseMedia(multiple: Bool) -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = "Choose Recordings"
        panel.allowedContentTypes = MediaFiles.importTypes
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = URL.moviesDirectory
        return panel.runModal() == .OK ? panel.urls : nil
    }

    /// "~/Movies/VideoEditor/<name>.vedproj", or "<name> 2.vedproj" etc. if that's taken.
    private static func newPackageURL(named name: String) throws -> URL {
        try FileManager.default.createDirectory(at: projectsFolder, withIntermediateDirectories: true)
        var n = 1
        while true {
            let candidate = projectsFolder.appending(path: (n == 1 ? name : "\(name) \(n)") + "." + ProjectStore.fileExtension)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
