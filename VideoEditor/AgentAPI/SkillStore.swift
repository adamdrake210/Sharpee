import AppKit
import Observation
import EditorCore

/// The AI's editing skills (AI-001): one Markdown file per skill in a folder shared by every
/// project (`~/Library/Application Support/VideoEditor/Skills`). Edited in Settings ▸ AI, or
/// in any text editor; the AI lists them and reads the one that fits before it edits.
/// (`-SkillsFolder <path>` uses another folder, for testing.)
@MainActor
@Observable
final class SkillStore {
    static let shared = SkillStore()

    private(set) var skills: [Skill] = []

    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: "SkillsFolder") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return URL.applicationSupportDirectory.appending(path: "VideoEditor/Skills")
    }

    private init() { reload() }

    /// Reads the folder again (it's made, with the starter skill, the first time).
    func reload() {
        let fm = FileManager.default
        let folder = Self.folder
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Skill.shortsStarter.markdown.write(to: folder.appending(path: Skill.shortsStarter.fileName), atomically: true, encoding: .utf8)
        }
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        skills = files.filter { $0.pathExtension.lowercased() == "md" }
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).map { Skill.parse($0, fileName: url.deletingPathExtension().lastPathComponent) }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func skill(named name: String) -> Skill? {
        let wanted = name.lowercased()
        return skills.first { $0.name.lowercased() == wanted } ?? skills.first { $0.name.lowercased().contains(wanted) }
    }

    /// Saves a skill (replacing `oldName`'s file if it was renamed).
    func save(_ skill: Skill, replacing oldName: String? = nil) throws {
        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let oldName, oldName != skill.name, let old = skills.first(where: { $0.name == oldName }) {
            try? FileManager.default.removeItem(at: folder.appending(path: old.fileName))
        }
        try skill.markdown.write(to: folder.appending(path: skill.fileName), atomically: true, encoding: .utf8)
        reload()
    }

    /// Moves a skill's file to the Trash (it can be put back from there).
    func delete(_ skill: Skill) {
        try? FileManager.default.trashItem(at: Self.folder.appending(path: skill.fileName), resultingItemURL: nil)
        reload()
    }

    /// "- Shorts editing: making or editing a YouTube Short" for each skill, for the AI.
    var summary: String {
        skills.map { "- \($0.name)" + ($0.useWhen.isEmpty ? "" : ": use when \($0.useWhen)") }.joined(separator: "\n")
    }
}
