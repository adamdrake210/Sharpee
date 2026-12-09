import Foundation
import EditorCore

/// Everything recorded in a project (REC-002, brief §5.10 "Takes"): the files in its
/// `recordings/` folder, grouped into takes ("Take 3 screen.mov" + "Take 3 camera.mov" are one
/// Screen & Camera take). Undoing a recording takes it out of the video but leaves its files, so
/// this list is how a take is never lost: it can be put back from the library sidebar.
struct Take: Identifiable, Hashable {
    /// "Take 3".
    let name: String
    let mode: Recorder.Mode
    /// The picture and voice files, in the order `placeTake` wants them (screen before camera).
    let files: [URL]
    /// The computer's sound, recorded alongside (REC-001).
    let computerSound: URL?
    /// When it was recorded (the first file's creation date).
    let date: Date
    var id: String { name }
}

enum TakeList {
    /// The parts of a take's file names after "Take N".
    private static let suffixes = [" screen", " camera", " voice", " computer sound"]

    /// Groups recording file names (with extensions) by take: "Take 3 screen.mov" → "Take 3".
    /// Files that aren't takes (no "Take " at the start) are left out.
    static func group(_ fileNames: [String]) -> [String: [String]] {
        var groups: [String: [String]] = [:]
        for file in fileNames {
            let stem = (file as NSString).deletingPathExtension
            guard stem.hasPrefix("Take ") else { continue }
            let name = suffixes.first { stem.hasSuffix($0) }.map { String(stem.dropLast($0.count)) } ?? stem
            groups[name, default: []].append(file)
        }
        return groups
    }

    /// What kind of take a group of files is. A camera take and a screen-only take are both
    /// "Take N.mov", so the mode saved when it was recorded (`remember`) decides; without one
    /// (takes from before), a camera take.
    static func mode(of files: [String], saved: Recorder.Mode?) -> Recorder.Mode {
        let stems = files.map { ($0 as NSString).deletingPathExtension }
        if stems.contains(where: { $0.hasSuffix(" screen") }), stems.contains(where: { $0.hasSuffix(" camera") }) { return .screenAndCamera }
        if stems.contains(where: { $0.hasSuffix(" voice") }) { return .voice }
        return saved == .screenOnly ? .screenOnly : .camera
    }

    /// The takes in a project's recordings folder, newest first.
    static func takes(in folder: URL) -> [Take] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        let saved = savedModes(in: folder)
        return group(names).map { name, files -> Take in
            let urls = files.map { folder.appending(path: $0) }
            let sound = urls.first { $0.deletingPathExtension().lastPathComponent.hasSuffix(" computer sound") }
            // Screen first, then camera (placeTake's order), then the rest.
            func rank(_ url: URL) -> Int {
                let stem = url.deletingPathExtension().lastPathComponent
                return stem.hasSuffix(" screen") ? 0 : stem.hasSuffix(" camera") ? 1 : 2
            }
            let main = urls.filter { $0 != sound }.sorted { rank($0) < rank($1) }
            let date = main.compactMap { (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate }.min() ?? .distantPast
            return Take(name: name, mode: mode(of: files, saved: saved[name]), files: main, computerSound: sound, date: date)
        }
        .filter { !$0.files.isEmpty }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.name.localizedStandardCompare($1.name) == .orderedDescending }
    }

    // MARK: The mode each take was recorded in

    /// Kept in `recordings/takes.json` ({"Take 3": "screenOnly"}).
    private static func modesFile(_ folder: URL) -> URL { folder.appending(path: "takes.json") }

    private static func savedModes(in folder: URL) -> [String: Recorder.Mode] {
        guard let data = try? Data(contentsOf: modesFile(folder)),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return raw.compactMapValues(Recorder.Mode.init(rawValue:))
    }

    /// Whether a take finished recording (its mode was noted when it was placed).
    static func finished(_ name: String, in folder: URL) -> Bool { savedModes(in: folder)[name] != nil }

    /// Notes the mode of a new take, so the list knows a screen-only "Take N.mov" from a camera one,
    /// and that it finished (an interrupted recording never gets here).
    static func remember(_ mode: Recorder.Mode, take name: String, in folder: URL) {
        var modes = savedModes(in: folder).mapValues(\.rawValue)
        modes[name] = mode.rawValue
        try? JSONEncoder().encode(modes).write(to: modesFile(folder))
    }

    /// "Take 3 screen" → "Take 3".
    static func takeName(of file: URL) -> String {
        let stem = file.deletingPathExtension().lastPathComponent
        return suffixes.first { stem.hasSuffix($0) }.map { String(stem.dropLast($0.count)) } ?? stem
    }
}

extension EditorSession {
    var recordingsFolder: URL? { packageURL?.appending(path: "recordings") }

    /// Everything recorded in this project, newest first.
    var takes: [Take] { recordingsFolder.map(TakeList.takes(in:)) ?? [] }

    /// The project's source for a recorded file, if it has one.
    func source(recordedAt url: URL) -> SourceMedia? {
        guard let packageURL else { return nil }
        let relative = String(url.standardizedFileURL.path.dropFirst(packageURL.standardizedFileURL.path.count + 1))
        return project.sources.first { $0.location == .recorded(relativePath: relative) }
    }

    /// The videos a take is used in (its picture or voice in a scene or on a layer).
    func videos(using take: Take) -> [Video] {
        let ids = Set(take.files.compactMap { source(recordedAt: $0)?.id })
        guard !ids.isEmpty else { return [] }
        return project.videos.filter { video in
            video.spine.contains { ids.contains($0.source) }
                || video.layers.contains { $0.items.contains { item in
                    if case .media(let id, _) = item.content { ids.contains(id) } else { false }
                } }
        }
    }

    /// Where a take first plays in the open video, if it's in it.
    func firstTime(of take: Take) -> Double? {
        let ids = Set(take.files.compactMap { source(recordedAt: $0)?.id })
        let scene = resolved.segments.first { ids.contains($0.segment.source) }?.timeline.start
        let layer = video.layers.flatMap(\.items).compactMap { item -> Double? in
            guard case .media(let id, _) = item.content, ids.contains(id) else { return nil }
            return resolved.itemTimes[item.id]?.start
        }.min()
        return [scene, layer].compactMap { $0 }.min()
    }

    /// Puts a take into the open video at the playhead again (e.g. one that was undone): as a
    /// scene, or on a layer. A voice take goes on a Voiceover layer.
    func placeTakeAgain(_ take: Take, asScene: Bool) {
        let at = playhead
        Task {
            if take.mode == .voice, let file = take.files.first {
                await placeVoiceover(file, at: at, footage: nil)
            } else {
                await placeTake(take.files, mode: take.mode, placement: asScene ? .scene : .layer, sound: recorder.sound,
                                at: at, computerSound: take.computerSound)
            }
        }
    }
}
