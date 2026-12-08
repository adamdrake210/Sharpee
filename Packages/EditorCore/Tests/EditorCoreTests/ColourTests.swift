import Foundation
import Testing
@testable import EditorCore

/// Colour adjustment (FX-002).
@MainActor @Suite struct ColourTests {
    @Test func oneSceneOrEveryScene() throws {
        var (p, videoID, _) = makeSimpleProject()
        // A second recording, after the first.
        let other = SourceMedia(name: "b.mov", location: .referenced(path: "/b.mov", bookmark: nil),
                                kind: .camera, duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        p.sources.append(other)
        p.videos[0].spine.append(Segment(source: other.id, range: TimeRange(0, 5)))
        let editor = Editor(project: p)
        try editor.apply(.split(videoID, at: 2), label: "Split")      // recording 1: two scenes
        let spine = { editor.project.video(videoID)!.spine }
        let warm = ColorAdjust(temperature: 0.3, exposure: 0.5)

        try editor.apply(.setSceneColor(videoID, spine()[0].id, warm), label: "Colour")
        #expect(spine().map(\.color) == [warm, nil, nil])

        // Same for the recording: both scenes of recording 1, not recording 2.
        try editor.apply(.setRecordingColor(videoID, spine()[0].source, warm), label: "Colour")
        #expect(spine().map(\.color) == [warm, warm, nil])

        // Out of range is held to the limits; all zero is stored as no adjustment.
        try editor.apply(.setSceneColor(videoID, spine()[2].id, ColorAdjust(exposure: 9, saturation: -3)), label: "Colour")
        #expect(spine()[2].color == ColorAdjust(exposure: 2, saturation: -1))
        try editor.apply(.setSceneColor(videoID, spine()[2].id, ColorAdjust()), label: "Colour")
        #expect(spine()[2].color == nil)

        try editor.apply(.setRecordingColor(videoID, nil, nil), label: "Reset")
        #expect(spine().allSatisfy { $0.color == nil })
        editor.undo()
        #expect(spine()[0].color == warm)
    }

    /// The colour survives saving, and older projects without it still open.
    @Test func savesAndLoads() throws {
        var (p, _, _) = makeSimpleProject()
        p.videos[0].spine[0].color = ColorAdjust(tint: -0.2, contrast: 0.1)
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        #expect(back.videos[0].spine[0].color == ColorAdjust(tint: -0.2, contrast: 0.1))
        // Without the key (an older project): no colour.
        var old = p
        old.videos[0].spine[0].color = nil
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(old)).videos[0].spine[0].color == nil)
    }

    /// White balance keeps the brightness the same, and warmer means more red, less blue.
    @Test func whiteBalanceGains() {
        let g = ColorAdjust(temperature: 0.5).channelGains
        #expect(g.red > 1 && g.blue < 1)
        #expect(abs(0.2126 * g.red + 0.7152 * g.green + 0.0722 * g.blue - 1) < 1e-9)
        let m = ColorAdjust(tint: 0.5).channelGains
        #expect(m.green < m.red && m.green < m.blue)
        let none = ColorAdjust().channelGains
        #expect(none.red == 1 && none.green == 1 && none.blue == 1)
    }

    /// Neutralise moves the average colour most of the way to grey.
    @Test func neutraliseMakesTheAverageGrey() {
        let (r, g, b) = (0.18, 0.16, 0.13)            // a warm cast (indoor light)
        let fix = ColorAdjust.neutralising(averageRed: r, green: g, blue: b)
        #expect(fix.temperature < 0)                  // cooler
        let gains = fix.channelGains
        let (r2, g2, b2) = (r * gains.red, g * gains.green, b * gains.blue)
        // The red-to-blue difference shrinks to about 30% of what it was (70% corrected).
        let before = log(r / b), after = log(r2 / b2)
        #expect(after > 0 && abs(after / before - 0.3) < 0.03)
        #expect(abs(log(g2) - (log(r2) + log(b2)) / 2) < abs(log(g) - (log(r) + log(b)) / 2))
        // A dark picture is brightened, a very bright one darkened, a normal one left alone.
        #expect(ColorAdjust.neutralising(averageRed: 0.03, green: 0.03, blue: 0.03).exposure > 1)
        #expect(ColorAdjust.neutralising(averageRed: 0.6, green: 0.6, blue: 0.6).exposure < -0.5)
        #expect(ColorAdjust.neutralising(averageRed: 0.25, green: 0.25, blue: 0.25).exposure == 0)
        // A picture that's nearly right is left alone.
        #expect(ColorAdjust.neutralising(averageRed: 0.18, green: 0.18, blue: 0.181).isNeutral)
        // A strong cast is only partly corrected.
        #expect(abs(ColorAdjust.neutralising(averageRed: 0.4, green: 0.1, blue: 0.02).temperature) <= 0.8)
    }
}
