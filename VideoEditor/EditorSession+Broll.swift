import Foundation
import EditorCore

/// B-roll search (Pixabay stock video): a clip goes over the video as a cut-away.
extension EditorSession {
    /// Opens B-roll search for a spot on the timeline (the right-clicked time, or the playhead).
    func openBrollSearch(at time: Double? = nil) {
        brollSearchTime = min(max(0, time ?? playhead), duration)
    }

    /// A Short (upright frame) lists upright clips first.
    var wantsPortraitBroll: Bool { video.canvas.isVertical }

    /// How long a clip placed at `time` plays: until the end of the sentence (like a searched
    /// image), but never longer than the clip itself.
    func brollLength(at time: Double, clipSeconds: Double) -> Double {
        let length = searchedImageLength(at: time)
        return clipSeconds > 0 ? min(length, clipSeconds) : length
    }

    /// Downloads a clip into the project and puts it on a video overlay layer at `time`,
    /// filling the frame, with its own sound off so the speech carries on. One undoable edit.
    /// `length`: how long it plays (default: to the end of the sentence); never longer than the clip.
    func insertBroll(_ result: BrollSearch.Result, at time: Double, length: Double? = nil) async throws {
        guard let file = result.bestFile() else { return }
        let temp = try await pausingAgent { try await BrollSearch.download(file) }
        defer { try? FileManager.default.removeItem(at: temp) }     // if it wasn't moved
        guard let url = try moveIntoMedia(temp, named: Self.fileName(for: result.credit.title), fileExtension: "mp4") else { return }
        try await placeProjectFile(url, kind: .video, credit: result.credit, at: time,
                                   length: length.map { result.duration > 0 ? min($0, result.duration) : $0 }
                                       ?? brollLength(at: time, clipSeconds: result.duration),
                                   muted: true, label: "Insert B-roll")
    }
}
