import Foundation
import CoreImage
import Testing
import EditorCore
@testable import VideoEditor

/// Phone & Camera (REC-012): the background around the phone's screen, the ring round the
/// camera circle, the takes list and the agent's set_background.
@MainActor @Suite(.serialized) struct PhoneRecordingAppTests {
    private func phoneSource(_ width: Int = 886, _ height: Int = 1920) -> SourceMedia {
        SourceMedia(name: "Take 1 phone", location: .recorded(relativePath: "recordings/Take 1 phone.mov"),
                    kind: .screen, duration: 6, fps: 30, pixelWidth: width, pixelHeight: height)
    }

    /// The colour of one pixel (0…1 per channel), x/y from the bottom left as Core Image counts.
    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
        var bytes = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255, Double(bytes[3]) / 255)
    }

    @Test func setBackgroundChangesTheVideoAndCanBeUndone() async throws {
        let session = sampleSession()
        let result = try await callToolForObject(session, "set_background", ["background": "blurred"])
        #expect(result["background"] as? String == "blurred")
        #expect((result["note"] as? String)?.contains("doesn't show") == true)     // no phone scene in the sample
        #expect(session.video.background == .blurred)
        let overview = AgentTools.overview(session)
        #expect(overview["background"] as? String == "blurred")
        _ = try await callTool(session, "set_background", ["background": "#336699"])
        #expect(session.video.background == .colour("#336699"))
        session.undo()                                  // (an agent's edits in a row undo together)
        #expect(session.video.background != .colour("#336699"))
        #expect(await refusal(session, "set_background", ["background": "glitter"])?.contains("paper, blurred, black") == true)
        #expect(await refusal(session, "set_background", [:]) != nil)
    }

    @Test func onlyANarrowScreenScenePicksABackground() {
        let session = sampleSession()
        #expect(session.showsBackground(phoneSource()))
        #expect(!session.showsBackground(phoneSource(2880, 1800)))           // a whole display fills the frame
        var camera = phoneSource(); camera.kind = .camera
        #expect(!session.showsBackground(camera))                            // a portrait camera clip fills (cropped)
    }

    @Test func phoneTakesAreListedAsPhoneAndCamera() {
        #expect(TakeList.mode(of: ["Take 3 phone.mov", "Take 3 camera.mov"], saved: nil) == .phoneAndCamera)
        #expect(TakeList.group(["Take 3 phone.mov", "Take 3 camera.mov"]) == ["Take 3": ["Take 3 phone.mov", "Take 3 camera.mov"]])
        #expect(TakeList.takeName(of: URL(fileURLWithPath: "/r/Take 3 phone.mov")) == "Take 3")
    }

    @Test func newPhoneTakesUseThePhoneLayout() {
        #expect(CameraLayoutLibrary.phoneLayout.name == CameraLayout.phoneName)
        #expect(CameraLayoutLibrary.phoneLayout.shape == .circle && CameraLayoutLibrary.phoneLayout.ring != nil)
        #expect(CameraLayoutLibrary.all.contains { $0.name == CameraLayout.phoneName })
    }

    @Test func paperIsLightAndTheSameEveryTime() {
        let canvas = CGSize(width: 320, height: 180)
        let a = SceneBackdrop.paper(canvas), b = SceneBackdrop.paper(canvas)
        #expect(a.extent == CGRect(origin: .zero, size: canvas))
        var total = 0.0
        for (x, y) in [(10, 10), (100, 50), (200, 120), (300, 170)] {
            let p = pixel(a, x, y)
            total += p.r
            #expect(p.r == pixel(b, x, y).r)
        }
        #expect(total / 4 > 0.75 && total / 4 < 0.95)                         // light grey, not black or white static
    }

    @Test func theOtherBackgroundsFillTheFrame() {
        let canvas = CGSize(width: 320, height: 180)
        let picture = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 90, height: 195))
        let colour = SceneBackdrop.image(.colour("#0000FF"), picture: picture, canvas: canvas)
        #expect(pixel(colour, 5, 5).b > 0.95 && pixel(colour, 5, 5).r < 0.05)
        let blurred = SceneBackdrop.image(.blurred, picture: picture, canvas: canvas)
        #expect(blurred.extent == CGRect(origin: .zero, size: canvas))
        #expect(pixel(blurred, 5, 90).r > 0.5)                                // the red picture, blurred out to the edge
        #expect(pixel(SceneBackdrop.image(.black, picture: picture, canvas: canvas), 5, 5).r == 0)
    }

    @Test func aRingIsDrawnRoundTheCircle() {
        let picture = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
        var shape = PictureShape.circle
        shape.ring = PictureShape.Ring(colour: "#00FF00", width: 0.05)      // 10 px
        let drawn = LayerOverlays.shaped(picture, shape)
        let edge = pixel(drawn, 100, 3), middle = pixel(drawn, 100, 100), corner = pixel(drawn, 2, 2)
        #expect(edge.g > 0.9 && edge.b < 0.1)                                 // the ring
        #expect(middle.b > 0.9 && middle.g < 0.1)                             // the picture
        #expect(corner.a < 0.05)                                              // outside the circle: see-through
    }

    /// 2026-12-18: "I can't hear the sound on my phone … on playback it was really loud." The
    /// recorder shows the phone's sound at the level it will have in the video, and a phone
    /// scene's audio slider is labelled as the phone's.
    @Test func thePhoneSoundMeterShowsTheLevelInTheVideo() {
        let recorder = sampleSession().recorder
        #expect(UserDefaults.app.object(forKey: "RecorderPhoneVolume") == nil || recorder.phoneVolume >= 0)
        recorder.phoneVolume = 0.5
        #expect(UserDefaults.app.double(forKey: "RecorderPhoneVolume") == 0.5)      // remembered
        // Nothing coming in yet: the meter is at the bottom, whatever the volume.
        #expect(recorder.phoneLevelInVideo < -100)
        recorder.phoneVolume = 0
        #expect(recorder.phoneLevelInVideo == -120)
        recorder.phoneVolume = Recorder.standardPhoneVolume
    }

    @Test func aPhoneTakeIsRecognised() {
        #expect(EditorSession.isPhoneTake(phoneSource()))
        var screen = phoneSource(); screen.name = "Take 1 screen"
        #expect(!EditorSession.isPhoneTake(screen))
        var camera = phoneSource(); camera.name = "Take 1 camera"; camera.kind = .camera
        #expect(!EditorSession.isPhoneTake(camera))
    }
}

