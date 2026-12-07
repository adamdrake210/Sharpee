import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Arrow keys move the selected picture (e.g. a screen recording) a few pixels at a time.
@MainActor @Suite struct NudgeTests {
    /// The sample project with a screen recording on a Screen layer, and a sound.
    func session() throws -> (EditorSession, Item, Item) {
        var (project, _) = SampleProject.make()
        let screen = Item(start: .absolute(0), end: .absolute(3), content: .title(text: "stand-in", style: "Default"),
                          transform: Transform(x: 0.5, y: 0.5, scale: 0.4))
        let sound = Item(start: .absolute(0), end: .absolute(3), content: .title(text: "sound", style: "Default"),
                         transform: Transform(x: 0, y: 0, scale: 1))
        project.videos[0].layers += [Layer(name: "Screen", kind: .screen, items: [screen]),
                                     Layer(name: "Sounds", kind: .sound, items: [sound])]
        return (try savedSession(project), screen, sound)
    }

    @Test func arrowsMoveTheSelectedPictureAndUndoTogether() throws {
        let (session, screen, _) = try session()
        defer { removeProject(session) }
        let width = Double(session.video.canvas.width), height = Double(session.video.canvas.height)
        session.selection = .item(screen.id)
        #expect(session.nudgeSelection(dx: -1, dy: 0, big: false))
        #expect(session.nudgeSelection(dx: -1, dy: 0, big: false))
        #expect(session.nudgeSelection(dx: 0, dy: 1, big: true))
        let moved = try #require(session.video.item(screen.id)?.item.transform)
        #expect(abs(moved.x - (0.5 - 8 / width)) < 1e-9)          // two presses left: 8 pixels
        #expect(abs(moved.y - (0.5 + 40 / height)) < 1e-9)        // ⇧↓: 40 pixels
        #expect(moved.scale == 0.4)                               // same size
        session.undo()
        #expect(session.video.item(screen.id)?.item.transform == screen.transform)   // one step back
    }

    @Test func soundsAndNothingSelectedDontMove() throws {
        let (session, _, sound) = try session()
        defer { removeProject(session) }
        session.selection = .none
        #expect(!session.nudgeSelection(dx: 1, dy: 0, big: false))
        session.selection = .item(sound.id)
        #expect(!session.nudgeSelection(dx: 1, dy: 0, big: false))
    }

    @Test func arrowsSlideASelectedTakeAcrossAShort() throws {
        let (session, _, _) = try session()
        defer { removeProject(session) }
        session.setVertical(true)
        session.setFollowFace(false)                     // centred: the crop starts in the middle
        let take = try #require(session.video.spine.first)
        session.select(items: [], scenes: [take.id])
        // The 3840 × 2160 recording is 1920 tall in the Short, so 1920 × 16/9 wide.
        let pictureWidth = 1920.0 * 3840 / 2160
        #expect(session.nudgeSelection(dx: 1, dy: 0, big: false))
        #expect(session.nudgeSelection(dx: 1, dy: 0, big: true))
        let x = try #require(session.video.spine.first?.cropX)
        #expect(abs(x - (0.5 - 44 / pictureWidth)) < 1e-9)       // → then ⇧→: the picture moved 44 px right
        #expect(!session.nudgeSelection(dx: 0, dy: 1, big: false))   // no room up or down
        session.undo()
        #expect(session.video.spine.first?.cropX == nil)          // one step back
    }

    @Test func aTakeInALandscapeVideoDoesntMove() throws {
        let (session, _, _) = try session()
        defer { removeProject(session) }
        let take = try #require(session.video.spine.first)
        session.select(items: [], scenes: [take.id])
        #expect(!session.nudgeSelection(dx: 1, dy: 0, big: false))
    }
}
