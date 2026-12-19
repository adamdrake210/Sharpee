import Foundation
import Observation
import EditorCore

/// One export running in the background (File ▸ Export, or an agent's export_video), and how
/// the last one ended. The session owns one; the Export panel, the Jobs list, the "Export
/// finished" alert and the agent's get_export all read it.
@MainActor
@Observable
final class ExportJob {
    /// Progress (0…1) while an export runs; nil when none is running.
    var progress: Double?
    /// The file of the last finished export (shows "Export finished" with Show in Finder).
    var finishedFile: URL?
    /// The file the running (or last) export writes, and how the last one ended (nil error:
    /// finished). For agents asking how their export is going.
    @ObservationIgnored private(set) var file: URL?
    @ObservationIgnored private(set) var ended: (finished: Bool, error: String?)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The translated subtitles being made (cancelled with the export).
    @ObservationIgnored private var translation: Task<[String: String], Error>?

    var isRunning: Bool { progress != nil }
    /// True once the video is done but the translated subtitles are still being made.
    var translatingSubtitles = false

    /// Runs `exporter`, then writes the subtitle files next to the video. `failed` gets the
    /// message if it goes wrong (not when it's cancelled).
    /// `translate` makes the subtitle files in other languages (code → SRT); it runs alongside
    /// the video. If it fails the video is still kept, and `failed` says why.
    func start(_ exporter: Exporter, subtitles: String?, translate: (@Sendable () async throws -> [String: String])? = nil,
               failed: @escaping (String) -> Void) {
        let url = exporter.destination
        progress = 0
        file = url
        ended = nil
        // The translation runs alongside the video (off the main thread: it's network calls).
        let translating: Task<[String: String], Error>? = translate.map { make in Task.detached { try await make() } }
        translation = translating
        task = Task { [weak self] in
            do {
                try await exporter.run { p in
                    Task { @MainActor in if self?.progress != nil { self?.progress = p } }
                }
                if let subtitles {
                    try subtitles.write(to: url.deletingPathExtension().appendingPathExtension("srt"),
                                        atomically: true, encoding: .utf8)
                }
                if let translating {
                    do {
                        self?.translatingSubtitles = true
                        let result = await translating.result      // (Cancel stops it too: `cancel()`.)
                        self?.translatingSubtitles = false
                        let files = try result.get()
                        try Task.checkCancellation()
                        for (code, srt) in files {      // video.cs.srt, video.es.srt
                            try srt.write(to: url.deletingPathExtension().appendingPathExtension("\(code).srt"),
                                          atomically: true, encoding: .utf8)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        failed("The video was exported, but the translated subtitles weren't: \(error.localizedDescription)")
                    }
                }
                self?.progress = nil
                self?.finishedFile = url
                self?.ended = (true, nil)
            } catch is CancellationError {
                translating?.cancel()
                self?.progress = nil
                self?.ended = (false, "The export was cancelled.")
            } catch {
                translating?.cancel()
                self?.progress = nil
                self?.ended = (false, error.localizedDescription)
                failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        translation?.cancel()
        task = nil
        progress = nil
        if file != nil, ended == nil { ended = (false, "The export was cancelled.") }
    }
}

extension EditorSession {
    /// The file name the Export panel and export_video suggest: "My talk.mp4", or
    /// "My talk - Short 1.mp4" for a Short.
    var suggestedExportName: String {
        video.kind == .short ? "\(project.name) - \(video.name)" : project.name
    }
}
