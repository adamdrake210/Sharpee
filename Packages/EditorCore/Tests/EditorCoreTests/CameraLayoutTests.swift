import Foundation
import Testing
@testable import EditorCore

/// Camera layouts (REC-006, brief §5.6): a camera on a layer as a bubble in a corner, full
/// frame, or hidden; and the shape a picture is shown in.
struct CameraLayoutTests {
    let canvas = Canvas.landscape
    let camera = Item(start: .absolute(0), end: .absolute(5), content: .media(SourceID(), speechLocked: false))
    let aspect = 9.0 / 16

    @Test func theStandardBubbleIsWhereTheOldOneWasButRounded() {
        let item = CameraLayout.standard.apply(to: camera, aspect: aspect, canvas: canvas)
        #expect(item.transform == Placement.bottomRight.transform(scale: 0.3, aspect: aspect, canvas: canvas))
        #expect(item.shape == .rounded)
        #expect(item.hidesPicture == nil)
    }

    @Test func aCircleIsASquareBoxInTheCorner() throws {
        let circle = try #require(CameraLayout.builtIn(named: "Screen + circle"))
        let item = circle.apply(to: camera, aspect: aspect, canvas: canvas)
        #expect(item.shape == .circle)
        #expect(item.shownAspect(picture: aspect) == 1)
        // The same gap in pixels from the right and the bottom edge.
        let wide = 16.0 / 9
        let right = (1 - item.transform.x - item.transform.scale) * Double(canvas.width)
        let bottom = (1 - item.transform.y - item.transform.scale * wide) * Double(canvas.height)
        #expect(abs(right - bottom) < 0.001)
        #expect(abs(right - Placement.margin * Double(canvas.width)) < 0.001)
    }

    @Test func cornersCameraOnlyAndScreenOnly() {
        let topLeft = CameraLayout(name: "x", corner: .topLeft, size: 0.2).apply(to: camera, aspect: aspect, canvas: canvas)
        #expect(topLeft.transform.x == Placement.margin && topLeft.transform.y == Placement.margin * 16 / 9)
        var full = CameraLayout(name: "x", show: .cameraOnly).apply(to: topLeft, aspect: aspect, canvas: canvas)
        #expect(full.transform == Transform(x: 0, y: 0, scale: 1) && full.shape == nil)
        full = CameraLayout(name: "x", show: .screenOnly).apply(to: full, aspect: aspect, canvas: canvas)
        #expect(full.hidesPicture == true)
        // Back to a bubble shows it again.
        #expect(CameraLayout.standard.apply(to: full, aspect: aspect, canvas: canvas).hidesPicture == nil)
    }

    @Test func anItemsLayoutCanBeReadBackToSaveIt() {
        for layout in CameraLayout.builtIn {
            let item = layout.apply(to: camera, aspect: aspect, canvas: canvas)
            var back = CameraLayout.of(item, aspect: aspect, canvas: canvas, name: layout.name)
            if layout.show != .bubble { back.size = layout.size; back.margin = layout.margin; back.shape = layout.shape; back.corner = layout.corner }
            #expect(back == layout, "\(layout.name)")
        }
    }

    @Test func itemsSavedBeforeShapesStillLoad() throws {
        var item = CameraLayout.builtIn(named: "Screen + circle")!.apply(to: camera, aspect: aspect, canvas: canvas)
        item.hidesPicture = true
        let back = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(back == item)
        var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(camera)) as? [String: Any])
        old["shape"] = nil; old["hidesPicture"] = nil
        let loaded = try JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(loaded.shape == nil && loaded.hidesPicture == nil)
    }

    @Test func aScreenAndCameraTakeUsesTheGivenLayout() throws {
        var p = Project.empty(name: "t")
        let screen = SourceMedia(name: "Take 1 screen", location: .recorded(relativePath: "recordings/Take 1 screen.mov"),
                                 kind: .screen, duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let cam = SourceMedia(name: "Take 1 camera", location: .recorded(relativePath: "recordings/Take 1 camera.mov"),
                              kind: .camera, duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let circle = try #require(CameraLayout.builtIn(named: "Screen + circle"))
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: cam, placement: .scene, sound: .both, at: 0,
                                                  video: p.videos[0].id, project: p, layout: circle) {
            try p.apply(op)
        }
        let bubble = try #require(p.videos[0].layers.flatMap(\.items).first { if case .media(cam.id, _) = $0.content { true } else { false } })
        #expect(bubble.shape == .circle && abs(bubble.transform.scale - 0.2) < 1e-9)
    }
}
