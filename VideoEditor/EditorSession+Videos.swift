import Foundation
import EditorCore

/// The project's videos (PROJ-001): the long-form plus Shorts. One is open in the editor at a
/// time; the toolbar's project menu switches between them.
extension EditorSession {
    var videos: [Video] { project.videos }

    /// Opens another video of the project in the editor (transcript, timeline and preview).
    func switchVideo(_ id: VideoID) {
        guard id != videoID, project.video(id) != nil else { return }
        playback?.pause()
        selection = .none
        videoID = id
        playhead = 0
        projectChanged()              // the player plays the new video
        playback?.seek(to: 0)
    }

    /// A Short (vertical, 1080×1920) from the selected words or stretch of the timeline
    /// (SHORT-001), added to the project and opened. It starts centre-cropped.
    func newShortFromSelection() {
        guard let range = selectedTimeRange else {
            lastError = "Select the words (or a stretch of the timeline) the Short should play."
            return
        }
        newShort(ranges: [range])
    }

    /// A Short playing these stretches of the current video, added as one undoable edit.
    @discardableResult
    func newShort(ranges: [TimeRange], name: String? = nil) -> VideoID? {
        let short = Shorts.make(from: resolved, ranges: ranges, name: name ?? Shorts.nextName(in: project))
        guard !short.spine.isEmpty else { lastError = "Those stretches are empty."; return nil }
        perform(.addVideo(short), label: "New Short \"\(short.name)\"")
        guard project.video(short.id) != nil else { return nil }
        switchVideo(short.id)
        return short.id
    }

    func renameVideo(_ id: VideoID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, project.video(id)?.name != clean else { return }
        perform(.renameVideo(id, clean), label: "Rename video")
    }

    /// Deletes a video (one undo step). The editor moves to the long-form (or the first video).
    func deleteVideo(_ id: VideoID) {
        guard videos.count > 1 else { return }
        if id == videoID, let other = videos.first(where: { $0.id != id && $0.kind == .longForm }) ?? videos.first(where: { $0.id != id }) {
            switchVideo(other.id)
        }
        perform(.deleteVideo(id), label: "Delete video")
    }
}

import SwiftUI

/// Rename Video and Delete Video (toolbar ▸ project name menu).
struct VideoPrompts: ViewModifier {
    @Bindable var session: EditorSession
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Video", isPresented: $session.renamingVideo) {
                TextField("Name", text: $name)
                Button("Rename") { session.renameVideo(session.videoID, to: name) }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: session.renamingVideo) { if session.renamingVideo { name = session.video.name } }
            .confirmationDialog("Delete \"\(session.video.name)\"?", isPresented: $session.deletingVideo) {
                Button("Delete Video", role: .destructive) { session.deleteVideo(session.videoID) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its cuts, titles and captions go; the recordings, transcript and the other videos stay. ⌘Z brings it back.")
            }
    }
}
