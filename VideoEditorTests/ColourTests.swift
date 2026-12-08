import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import EditorCore
@testable import VideoEditor

/// Colour adjustment of scenes (FX-002): Neutralise and the agent's set_scene colour fields.
@MainActor @Suite struct ColourTests {
    /// A project whose only scene is a photo with a warm (orange) cast, saved with its file.
    func warmPhotoSession() throws -> EditorSession {
        var project = Project(name: "Warm")
        let photo = SourceMedia(name: "warm.png", location: .recorded(relativePath: "media/warm.png"),
                                kind: .image, duration: 3, fps: 30, pixelWidth: 64, pixelHeight: 36)
        project.sources = [photo]
        var video = Video(name: "Long-form")
        video.spine = [Segment(source: photo.id, range: TimeRange(0, 3))]
        project.videos = [video]
        let session = try savedSession(project)
        let folder = try #require(session.packageURL).appending(path: "media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writePNG(red: 0.62, green: 0.45, blue: 0.30, to: folder.appending(path: "warm.png"))
        return session
    }

    func writePNG(red: Double, green: Double, blue: Double, to url: URL) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(colorSpace: space, components: [red, green, blue, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func neutraliseCoolsAWarmPicture() async throws {
        let session = try warmPhotoSession()
        defer { removeProject(session) }
        let id = session.video.spine[0].id
        let fix = try #require(await session.neutralise(id))
        #expect(fix.temperature < -0.3)                          // cooler, to cancel the orange
        #expect(session.video.spine[0].color == fix)
        #expect(!session.isNeutralising(id))
        session.undo()
        #expect(session.video.spine[0].color == nil)             // one undoable edit
    }

    @Test func agentSetsAndResetsColour() async throws {
        let session = sampleSession()
        let r = try await callToolForObject(session, "set_scene", ["at": 1.0, "temperature": 0.3, "exposure": 0.5])
        let scene = try #require(session.scenePiece(at: 1)?.segment)
        #expect(scene.color == ColorAdjust(temperature: 0.3, exposure: 0.5))
        let colour = try #require(r["colour"] as? [String: Any])
        #expect(num(colour["exposure"]) == 0.5)

        // Only the given value changes.
        _ = try await callTool(session, "set_scene", ["at": 1.0, "saturation": -1.0])
        #expect(session.scenePiece(at: 1)?.segment.color == ColorAdjust(temperature: 0.3, exposure: 0.5, saturation: -1))

        // The whole recording, then back to as recorded.
        _ = try await callTool(session, "set_scene", ["at": 1.0, "colour_for_recording": true])
        #expect(session.video.spine.filter { $0.source == scene.source }.allSatisfy { $0.color == scene.color.map { var c = $0; c.saturation = -1; return c } })
        _ = try await callTool(session, "set_scene", ["at": 1.0, "reset_colour": true])
        #expect(session.scenePiece(at: 1)?.segment.color == nil)
    }

    @Test func neutraliseIsRefusedWithoutAFile() async {
        let session = sampleSession()                            // its recordings aren't on disk
        #expect(await refusal(session, "set_scene", ["at": 1.0, "neutralise_colour": true])?.contains("Couldn't measure") == true)
    }
}
