import AppKit
import Observation
import EditorCore

/// The user's animation styles (ANIM-002): one Markdown file per style in a folder shared by
/// every project (`~/Library/Application Support/VideoEditor/Animation Styles`), edited in
/// Settings ▸ AI or any text editor. One is the default; the AI uses it unless asked for another.
/// (`-AnimationStylesFolder <path>` uses another folder, for testing.)
@MainActor
@Observable
final class AnimationStyleStore {
    static let shared = AnimationStyleStore()

    private(set) var styles: [AnimationStyle] = []

    static var folder: URL {
        if let path = UserDefaults.app.string(forKey: "AnimationStylesFolder") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return URL.applicationSupportDirectory.appending(path: "VideoEditor/Animation Styles")
    }

    /// The default style's name (Settings).
    static let defaultKey = "DefaultAnimationStyle"

    private init() { reload() }

    /// Reads the folder again (it's made, with the Clean style, the first time).
    func reload() {
        let fm = FileManager.default
        let folder = Self.folder
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? AnimationStyle.clean.markdown.write(to: folder.appending(path: AnimationStyle.clean.fileName), atomically: true, encoding: .utf8)
        }
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        styles = files.filter { $0.pathExtension.lowercased() == "md" }
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).map { AnimationStyle.parse($0, fileName: url.deletingPathExtension().lastPathComponent) }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The default style: the one chosen in Settings, else the first, else Clean.
    var defaultStyle: AnimationStyle {
        let name = UserDefaults.app.string(forKey: Self.defaultKey) ?? ""
        return styles.first { $0.name == name } ?? styles.first ?? .clean
    }

    func setDefault(_ style: AnimationStyle) {
        UserDefaults.app.set(style.name, forKey: Self.defaultKey)
    }

    /// A style by name (any case, or the start of it), or nil.
    func style(named name: String) -> AnimationStyle? {
        let wanted = name.lowercased()
        return styles.first { $0.name.lowercased() == wanted } ?? styles.first { $0.name.lowercased().hasPrefix(wanted) }
    }

    /// Saves a style (replacing `oldName`'s file if it was renamed; the default follows a rename).
    func save(_ style: AnimationStyle, replacing oldName: String? = nil) throws {
        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let oldName, oldName != style.name, let old = styles.first(where: { $0.name == oldName }) {
            try? FileManager.default.removeItem(at: folder.appending(path: old.fileName))
            if UserDefaults.app.string(forKey: Self.defaultKey) == oldName { setDefault(style) }
        }
        try style.markdown.write(to: folder.appending(path: style.fileName), atomically: true, encoding: .utf8)
        reload()
    }

    /// Moves a style's file to the Trash (it can be put back from there).
    func delete(_ style: AnimationStyle) {
        try? FileManager.default.trashItem(at: Self.folder.appending(path: style.fileName), resultingItemURL: nil)
        reload()
    }
}
