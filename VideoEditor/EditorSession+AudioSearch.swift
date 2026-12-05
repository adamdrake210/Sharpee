import Foundation
import EditorCore

/// Where the music or sound-effect search sheet puts its file, and which kind it searches.
struct AudioSearchRequest: Equatable {
    var time: Double
    var kind: AudioSearch.Kind
}

/// Music and sound-effect search (Openverse): the file goes on a music or sounds layer.
extension EditorSession {
    /// Opens the search for a spot on the timeline (the right-clicked time, or the playhead).
    func openAudioSearch(_ kind: AudioSearch.Kind, at time: Double? = nil) {
        audioSearch = AudioSearchRequest(time: min(max(0, time ?? playhead), duration), kind: kind)
    }

    /// Downloads a song or sound into the project and puts it on the timeline at `time`, one
    /// undoable edit. Music goes on a Music layer (turned down while you speak) and plays until
    /// the end of the video or of the song; a sound effect goes on a Sounds layer and plays in
    /// full (but not past the end of the video).
    func insertSearchedAudio(_ result: AudioSearch.Result, kind: AudioSearch.Kind, at time: Double) async throws {
        let temp = try await AudioSearch.download(result)
        defer { try? FileManager.default.removeItem(at: temp) }     // if it wasn't moved
        let fallback = kind == .music ? "Music" : "Sound"
        let name = result.credit.title.isEmpty ? fallback : Self.fileName(for: result.credit.title)
        guard let url = try moveIntoMedia(temp, named: name, fileExtension: "mp3") else { return }
        try await placeProjectFile(url, kind: .audio, credit: result.credit, at: time,
                                   length: max(1, duration - time), muted: false,
                                   label: kind == .music ? "Insert music" : "Insert sound effect",
                                   layerKind: kind == .music ? .music : .sound)
    }
}
