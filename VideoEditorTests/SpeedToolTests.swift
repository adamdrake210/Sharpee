import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Speed changes and freeze frames: the agent tools set_speed and freeze_frame, and the
/// session's menu actions.
@MainActor
struct SpeedToolTests {
    @Test func setSpeedPlaysWordsFasterAndTheVideoGetsShorter() async throws {
        let session = sampleSession()
        let before = session.resolved.duration
        let first = try #require(session.resolved.wordTimes[session.resolved.keptWords[2]])
        let last = try #require(session.resolved.wordTimes[session.resolved.keptWords[9]])
        let result = try await callToolForObject(session, "set_speed", ["from_word": 2, "to_word": 9, "speed": 2])
        #expect(num(result["speed"]) == 2)
        let saved = (last.end - first.start) / 2
        #expect(abs(session.resolved.duration - (before - saved)) < 0.02)
        #expect(abs((num(result["change_seconds"]) ?? 0) + saved) < 0.02)
        #expect(session.video.spine.contains { $0.speed == 2 })
        #expect(session.editor.undoLabel == "Speed 2×")

        // Back to normal over the same words (now at their new times).
        _ = try await callTool(session, "set_speed", ["from_word": 2, "to_word": 9, "speed": 1])
        #expect(!session.video.spine.contains { $0.speed != nil })
        #expect(abs(session.resolved.duration - before) < 0.02)
    }

    @Test func setSpeedRefusesNonsense() async {
        let session = sampleSession()
        #expect(await refusal(session, "set_speed", ["from": 1.0, "to": 3.0, "speed": 9]) == "Give a speed from 0.25 to 4 (1 = normal).")
        #expect(await refusal(session, "set_speed", ["speed": 2])?.contains("from_word/to_word or from/to") == true)
    }

    @Test func freezeFrameHoldsThePictureAndMovesWhatFollows() async throws {
        let session = sampleSession()
        let before = session.resolved.duration
        let word = session.resolved.keptWords[20]
        let wordTime = try #require(session.resolved.wordTimes[word]?.start)
        let result = try await callToolForObject(session, "freeze_frame", ["time": wordTime - 0.5, "seconds": 3])
        #expect(num(result["to"]).map { abs($0 - (wordTime + 2.5)) < 0.02 } == true)
        #expect(abs(session.resolved.duration - (before + 3)) < 0.001)
        #expect(abs((session.resolved.wordTimes[word]?.start ?? 0) - (wordTime + 3)) < 0.001)
        #expect(session.video.spine.contains { $0.hold == 3 })
        #expect(session.editor.undoLabel == "Freeze frame")
    }

    @Test func freezeFrameRefusesTimesOutsideTheVideoAndSillyLengths() async {
        let session = sampleSession()
        #expect(await refusal(session, "freeze_frame", ["time": 99_999.0])?.hasPrefix("Give a time inside the video") == true)
        #expect(await refusal(session, "freeze_frame", ["time": 1.0, "seconds": 60]) == "Hold it for 0.1 to 30 seconds.")
    }

    @Test func theMenusActOnTheSelection() {
        let session = sampleSession()
        let before = session.resolved.duration
        session.setSpeed(2)                         // nothing selected: nothing happens
        #expect(session.resolved.duration == before)
        session.selection = .range(TimeRange(2, 6))
        session.setSpeed(2)
        #expect(abs(session.resolved.duration - (before - 2)) < 0.01)
        session.seek(to: 1)
        session.insertFreeze(seconds: 1)
        #expect(abs(session.resolved.duration - (before - 1)) < 0.01)
        // The timeline shows both.
        let labels = TimelineData(session: session).speeds.map(\.label)
        #expect(labels.contains("2×") && labels.contains("Freeze 1.0 s"))
    }
}
