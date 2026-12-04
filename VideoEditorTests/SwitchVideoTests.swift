import AppKit
import Testing
import EditorCore
@testable import VideoEditor

/// Switching to another video (a Short) isn't an edit, so the project's revision doesn't
/// change. The timeline and transcript used to rebuild only when the revision changed, so
/// they kept showing the previous video until the next edit.
@MainActor
@Suite struct SwitchVideoTests {
    /// The sample project with a Short of its first 5 seconds added (the long video still open).
    func sessionWithShort() throws -> (session: EditorSession, long: VideoID, short: VideoID) {
        let session = EditorSession.sample()
        session.selection = .none        // (switching clears it, which would redraw anyway)
        let long = session.videoID
        let short = Shorts.make(from: session.resolved, ranges: [TimeRange(0, 5)], name: "Short")
        session.perform([.addVideo(short)], label: "New Short")
        try #require(session.project.video(short.id) != nil)
        return (session, long, short.id)
    }

    @Test func theTimelineShowsTheVideoSwitchedTo() throws {
        let (session, long, short) = try sessionWithShort()
        let view = TimelineView(session: session, viewport: TimelineViewport())
        view.refreshDataIfNeeded()
        let longDuration = view.data.duration

        session.switchVideo(short)
        view.refreshDataIfNeeded()
        let fresh = TimelineView(session: session, viewport: TimelineViewport())
        fresh.refreshDataIfNeeded()
        #expect(view.data.duration == fresh.data.duration)
        #expect(view.data.duration != longDuration)

        session.switchVideo(long)                       // and back again
        view.refreshDataIfNeeded()
        #expect(view.data.duration == longDuration)
    }

    @Test func theTranscriptShowsTheVideoSwitchedTo() throws {
        let (session, _, short) = try sessionWithShort()
        func layOut(_ view: TranscriptTextView) {
            view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            view.relayoutIfNeeded()
        }
        let view = TranscriptTextView(session: session)
        layOut(view)
        let longWords = view.layout.words

        session.switchVideo(short)
        layOut(view)
        let fresh = TranscriptTextView(session: session)
        layOut(fresh)
        #expect(view.layout.words == fresh.layout.words)
        #expect(view.layout.words != longWords)
    }

    @Test func theContentKeyChangesWithTheVideoAsWellAsWithEdits() throws {
        let (session, long, short) = try sessionWithShort()
        let before = session.contentKey
        session.switchVideo(short)
        #expect(session.contentKey != before)
        #expect(session.contentKey.revision == before.revision)   // not an edit
        session.switchVideo(long)
        #expect(session.contentKey == before)
    }
}
