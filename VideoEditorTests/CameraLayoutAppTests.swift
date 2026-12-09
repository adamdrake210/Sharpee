import Foundation
import CoreImage
import Testing
import EditorCore
@testable import VideoEditor

/// Layouts from the library on a camera over a screen recording (REC-006), and the agent's
/// update_item layout.
@MainActor @Suite(.serialized) struct CameraLayoutAppTests {
    /// The sample session with a camera video on a layer from 2 s to 8 s, selected.
    private func sessionWithCamera() throws -> (EditorSession, ItemID) {
        let session = sampleSession()
        let camera = SourceMedia(name: "Take 1 camera", location: .recorded(relativePath: "recordings/Take 1 camera.mov"),
                                 kind: .camera, duration: 6, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let item = Item(start: .absolute(2), end: .absolute(8), content: .media(camera.id, speechLocked: false),
                        transform: Transform(x: 0.6, y: 0.6, scale: 0.3))
        let layer = Layer(name: "Recordings", kind: .video)
        session.perform([.addSource(camera), .addLayer(session.videoID, layer),
                         .insertItem(session.videoID, layer.id, item)], label: "test")
        session.selection = .item(item.id)
        return (session, item.id)
    }

    @Test func aLayoutGoesOnTheSelectedCameraInOneStep() throws {
        let (session, id) = try sessionWithCamera()
        let circle = try #require(CameraLayoutLibrary.layout(named: "Screen + circle"))
        #expect(session.applyLayout(circle) == 1)
        #expect(session.video.item(id)?.item.shape == .circle)
        #expect(session.applyLayout(circle) == 0)                       // already like that
        session.undo()
        #expect(session.video.item(id)?.item.shape == nil)
    }

    @Test func withNothingSelectedTheCameraAtThePlayheadIsUsed() throws {
        let (session, id) = try sessionWithCamera()
        session.selection = .none
        session.seek(to: 1)
        #expect(session.layoutTargets.isEmpty)                          // not showing yet
        session.seek(to: 4)
        #expect(session.layoutTargets.map(\.id) == [id])
        session.applyLayout(try #require(CameraLayoutLibrary.layout(named: "Screen only")))
        #expect(session.video.item(id)?.item.hidesPicture == true)
    }

    @Test func aCamerasLayoutCanBeSavedAndMadeTheDefault() throws {
        let (session, id) = try sessionWithCamera()
        session.applyLayout(CameraLayout(name: "x", corner: .topLeft, size: 0.2, shape: .circle))
        let saved = session.saveLayout(of: try #require(session.video.item(id)?.item), name: "My corner")
        #expect(saved.corner == .topLeft && saved.shape == .circle && abs(saved.size - 0.2) < 0.001)
        #expect(CameraLayoutLibrary.layout(named: "my corner") == saved)
        CameraLayoutLibrary.setDefault("My corner")
        #expect(CameraLayoutLibrary.defaultLayout == saved)
        CameraLayoutLibrary.delete("My corner")
        #expect(CameraLayoutLibrary.defaultLayout == .standard)          // its default goes with it
    }

    @Test func agentLayoutsAreListedAndUsedByName() async throws {
        let (session, id) = try sessionWithCamera()
        let library = try await callToolForObject(session, "list_library")
        let layouts = try #require(library["layouts"] as? [[String: Any]])
        #expect(layouts.contains { $0["name"] as? String == "Camera only" })
        try await callTool(session, "update_item", ["id": id.uuid.uuidString, "layout": "camera only"])
        #expect(session.video.item(id)?.item.transform == Transform(x: 0, y: 0, scale: 1))
        #expect(await refusal(session, "update_item", ["id": id.uuid.uuidString, "layout": "Tiny"])?.hasPrefix("No layout called") == true)
        let title = try await callToolForObject(session, "add_title", ["text": "Hi"])
        #expect(await refusal(session, "update_item", ["id": title["id"] as! String, "layout": "Camera only"])
                == "layout is for a camera or other video on a layer.")
    }
}

/// The compositor's shapes: a 16:9 picture as a circle is cut to a centred square, see-through
/// outside the circle.
@Suite struct PictureShapeDrawingTests {
    private func alpha(_ image: CIImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return pixel[3]
    }

    @Test func aCircleIsASquareWithClearCorners() {
        let picture = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 90))
        let circle = LayerOverlays.shaped(picture, .circle)
        #expect(circle.extent == CGRect(x: 35, y: 0, width: 90, height: 90))
        #expect(alpha(circle, x: 80, y: 45) == 255)          // centre
        #expect(alpha(circle, x: 36, y: 1) == 0)             // corner, outside the circle
        let rounded = LayerOverlays.shaped(picture, .rounded)
        #expect(rounded.extent == picture.extent)            // its own shape
        #expect(alpha(rounded, x: 0, y: 0) == 0 && alpha(rounded, x: 10, y: 45) == 255)
    }

    /// At 4K the circle needs a 1080-pixel corner radius: still a circle, not a rounded square.
    @Test func aCircleFrom4KFootageIsRound() {
        let picture = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let circle = LayerOverlays.shaped(picture, .circle)
        let c = circle.extent
        #expect(c.width == 2160 && c.height == 2160)
        // On the diagonal, just outside the circle (radius 1080) but inside a rounded square.
        let d = 1100 / 2.0.squareRoot()
        #expect(alpha(circle, x: Int(c.midX + d), y: Int(c.midY + d)) == 0)
        #expect(alpha(circle, x: Int(c.midX + 1000 / 2.0.squareRoot()), y: Int(c.midY + 1000 / 2.0.squareRoot())) == 255)
    }
}
