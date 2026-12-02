import Foundation
import EditorCore

/// A marker's note being typed: a new marker (M at the playhead) or one being edited.
struct MarkerDraft: Identifiable {
    let id: MarkerID
    let isNew: Bool
    /// Where a new marker goes (timeline seconds).
    let time: Double
    var note: String
    /// Playback was running when M was pressed: it carries on after the note is saved.
    let resume: Bool
}

/// Markers with instructions (FLOW-002, Marker.swift in EditorCore): M drops a marker at the
/// playhead and asks for a note ("rock intro here"); Run Markers has Claude carry out every
/// marker still to do, as one undo step, and mark each one done or couldn't-do.
extension EditorSession {
    /// The video's markers with their times, in time order.
    var placedMarkers: [(marker: Marker, time: Double)] { resolved.placedMarkers }
    var markersToDo: Int { video.markers.filter { $0.status == .todo }.count }

    /// M: a new marker at the playhead. Playback pauses while the note is typed.
    func addMarkerAtPlayhead() {
        let playing = isPlaying
        if playing { pausePlayback() }
        markerDraft = MarkerDraft(id: MarkerID(), isNew: true, time: playhead, note: "", resume: playing)
    }

    /// Opens a marker's note to change it.
    func editMarker(_ id: MarkerID) {
        guard let m = video.marker(id) else { return }
        markerDraft = MarkerDraft(id: id, isNew: false, time: resolved.resolve(m.at), note: m.note, resume: false)
    }

    /// Saves the note being typed. An empty note drops a new marker (and deletes an existing
    /// one). A changed note makes the marker "to do" again.
    func saveMarkerDraft() {
        guard let draft = markerDraft else { return }
        markerDraft = nil
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isNew {
            if !note.isEmpty {
                perform(.addMarker(videoID, Marker(at: resolved.anchor(at: draft.time), note: note)), label: "Add marker")
            }
        } else if note.isEmpty {
            deleteMarkers([draft.id])
        } else if var m = video.marker(draft.id), m.note != note {
            m.note = note
            m.status = .todo
            m.reply = nil
            perform(.updateMarker(videoID, m), label: "Edit marker")
        }
        if draft.resume && !isPlaying { togglePlay() }
    }

    func cancelMarkerDraft() {
        let resume = markerDraft?.resume ?? false
        markerDraft = nil
        if resume && !isPlaying { togglePlay() }
    }

    func deleteMarkers(_ ids: [MarkerID]) {
        guard !ids.isEmpty else { return }
        perform(.deleteMarkers(videoID, ids), label: ids.count == 1 ? "Delete marker" : "Delete \(ids.count) markers")
    }

    /// Removes the markers that are done (those that couldn't be done stay).
    func clearDoneMarkers() {
        deleteMarkers(video.markers.filter { $0.status == .done }.map(\.id))
    }

    /// Sets a marker back to "to do", e.g. to have it run again.
    func resetMarker(_ id: MarkerID) {
        guard var m = video.marker(id), m.status != .todo else { return }
        m.status = .todo
        m.reply = nil
        perform(.updateMarker(videoID, m), label: "Marker to do again")
    }

    /// The words the transcript shows around a time, with "▮" where the time is: what "here"
    /// and "this sentence" in a note refer to.
    func markerContext(at time: Double, before: Int = 12, after: Int = 20) -> String {
        let words = scriptTokens.compactMap { t -> (String, TimeRange)? in
            if case .word(_, let text, let range) = t { (text, range) } else { nil }
        }
        let i = words.firstIndex { $0.1.end > time } ?? words.count
        let head = words[max(0, i - before)..<i].map(\.0)
        let tail = words[i..<min(words.count, i + after)].map(\.0)
        return (head + ["▮"] + tail).joined(separator: " ")
    }

    /// Run Markers: Claude carries out every marker still to do in one run (one undo step),
    /// shown in the command bar.
    func runMarkers() {
        let todo = placedMarkers.filter { $0.marker.status == .todo }
        guard !todo.isEmpty else { return }
        let list = todo.map { m in
            "- id \(m.marker.id.uuid.uuidString) at \(String(format: "%.2f", m.time)) s: \"\(m.marker.note)\"\n  heard there: \(markerContext(at: m.time))"
        }.joined(separator: "\n")
        let instruction = """
            Carry out my markers. While watching, I dropped markers with instructions at moments \
            of the video. Do what each one says at its time ("here", "this sentence" and the like \
            mean the words at the marker, shown with ▮). Then call complete_marker for every \
            marker: done with a few words on what you did, or failed with the reason.

            \(list)
            """
        commandBarShown = true
        assistant.start(instruction, session: self, effort: "medium")
    }
}
