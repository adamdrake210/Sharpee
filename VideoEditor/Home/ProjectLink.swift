import AppKit
import EditorCore

/// Links to projects, e.g. to hand to an AI agent ("make a Short from this project"):
///
///     sharpee://open?project=<project id>&path=<where it is>&video=<a video in it>
///
/// (Links from before the app was called Sharpee start with videoeditor:// and still work.)
///
/// File ▸ Copy Project Link (and Home ▸ right-click ▸ Copy Link) make one. Clicking it opens the
/// project in the app; agents pass it to the `open_project` tool.
///
/// The link carries both the project's id (which never changes, even when it's renamed) and
/// its path (quick to check). A renamed or moved project is found again by its id among the
/// projects the app knows: the projects folder plus recently opened ones.
enum ProjectLink {
    static let scheme = "sharpee"
    /// The app's old name: links made before it was renamed.
    static let oldScheme = "videoeditor"

    /// The link to the project at `package` (optionally to one of its videos).
    static func make(package: URL, id: ProjectID, video: String? = nil) -> String {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "project", value: id.uuid.uuidString),
                        URLQueryItem(name: "path", value: package.path)]
        if let video { c.queryItems?.append(URLQueryItem(name: "video", value: video)) }
        return c.string ?? ""
    }

    /// The link to a project on disk (reads its id from project.json); nil if it can't be read.
    static func make(package: URL) -> String? {
        head(of: package).map { make(package: package, id: $0.id) }
    }

    /// Finds a project from a link, a path to a .vedproj, or a project's name. Returns where it
    /// is and the video the link names (if any), or a message saying why it wasn't found.
    static func find(_ text: String) -> Result<(package: URL, video: String?), Failure> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = knownProjects()

        // A link.
        if [scheme, oldScheme].contains(where: { text.lowercased().hasPrefix($0 + ":") }), let c = URLComponents(string: text) {
            func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
            let id = value("project").flatMap(UUID.init(uuidString:)).map(ProjectID.init)
            let video = value("video")
            // Where the link says, if the project there is still the same one (a copy made with
            // Duplicate has the same id, so the path decides between them).
            if let path = value("path") {
                let url = URL(fileURLWithPath: path)
                if let head = head(of: url), id == nil || head.id == id { return .success((url, video)) }
            }
            if let id, let url = known.first(where: { head(of: $0)?.id == id }) { return .success((url, video)) }
            return .failure(Failure("That project isn't there any more (moved to another drive, or deleted?)."))
        }

        // A path.
        if text.hasPrefix("/") || text.hasPrefix("~") {
            let url = URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
            guard head(of: url) != nil else { return .failure(Failure("There's no project at \(text).")) }
            return .success((url, nil))
        }

        // A name: exact (any capitals), or the only one containing it.
        func name(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }
        let wanted = text.lowercased()
        if let exact = known.first(where: { name($0).lowercased() == wanted }) { return .success((exact, nil)) }
        let partial = known.filter { name($0).lowercased().contains(wanted) }
        if partial.count == 1 { return .success((partial[0], nil)) }
        return .failure(Failure("No single project called \"\(text)\". The projects are: "
                                + known.map(name).joined(separator: ", ") + "."))
    }

    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    /// Every project the app knows that's on disk: the ones in the projects folder, then
    /// recently opened ones elsewhere (as on the home screen).
    static func knownProjects() -> [URL] {
        let fm = FileManager.default
        var urls = ((try? fm.contentsOfDirectory(at: AppState.projectsFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == ProjectStore.fileExtension }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for path in ProjectIndex.recents {
            let url = URL(fileURLWithPath: path)
            guard !urls.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) else { continue }
            urls.append(url)
        }
        return urls.filter { fm.fileExists(atPath: $0.appending(path: "project.json").path) }
    }

    /// A project's id and name, read from its project.json without decoding the rest.
    static func head(of package: URL) -> (id: ProjectID, name: String)? {
        struct Head: Decodable { let id: ProjectID; let name: String }
        guard let data = try? Data(contentsOf: package.appending(path: "project.json")),
              let head = try? JSONDecoder().decode(Head.self, from: data) else { return nil }
        return (head.id, head.name)
    }
}

extension AppState {
    /// Opens the project a link points to (a click on a sharpee:// link), and the video it
    /// names. Problems show in the window's error alert.
    func openLink(_ link: String) {
        switch ProjectLink.find(link) {
        case .failure(let failure):
            session.lastError = failure.message
        case .success(let (package, video)):
            open(package)             // (just shows it if it's the open one)
            guard isOpen(package) else { return }       // (not while exporting)
            showingHome = false
            if let video, let v = session.project.videos.first(where: { $0.name == video }) { session.switchVideo(v.id) }
        }
    }

    /// File ▸ Copy Project Link: the open project's link (to the open video), on the clipboard.
    func copyProjectLink() {
        guard let package = session.packageURL else { return }
        let link = ProjectLink.make(package: package, id: session.project.id, video: session.video.name)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
}
