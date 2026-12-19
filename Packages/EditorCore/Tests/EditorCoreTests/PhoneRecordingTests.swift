import Foundation
import Testing
@testable import EditorCore

/// Phone & Camera takes (REC-012): the phone's screen in the middle over a background, the
/// camera in a ringed circle on the right, the words from the camera's microphone.
@Suite struct PhoneRecordingTests {
    func phone(_ seconds: Double = 5) -> SourceMedia {
        SourceMedia(name: "Take 1 phone", location: .recorded(relativePath: "recordings/Take 1 phone.mov"),
                    kind: .screen, duration: seconds, fps: 30, pixelWidth: 886, pixelHeight: 1920)
    }
    func camera(_ seconds: Double = 5) -> SourceMedia {
        SourceMedia(name: "Take 1 camera", location: .recorded(relativePath: "recordings/Take 1 camera.mov"),
                    kind: .camera, duration: seconds, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    }

    @Test func thePhoneGoesInTheSceneWithARingedCircleAndPaperBehind() throws {
        var (p, vid, _) = makeSimpleProject()
        let phone = phone(), camera = camera()
        for op in Recordings.placePhoneAndCamera(phone: phone, camera: camera, placement: .scene, sound: .keepScene,
                                                 at: 6, video: vid, project: p) { try p.apply(op) }
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.segments.first { $0.segment.source == phone.id }?.timeline == TimeRange(6, 11))
        #expect(p.videos[0].background == .paper)
        let bubble = try #require(p.videos[0].layers.flatMap(\.items).first { if case .media(camera.id, _) = $0.content { true } else { false } })
        #expect(bubble.shape?.aspect == 1 && bubble.shape?.corners == 0.5)        // a circle
        #expect(bubble.shape?.ring?.colour == "#8DB255")
        // On the right, clear of the phone (which fills the middle ~26% of the width).
        #expect(bubble.transform.scale == 0.2 && abs(bubble.transform.x - 0.7) < 1e-9)
        #expect(bubble.volume == nil)                                             // the microphone plays
    }

    /// 2026-12-18: the phone's sound (Duolingo) came in much louder than the voice. The
    /// recorder's "In the video" level is the phone's volume from the start, scene or layer.
    @Test func thePhoneSoundGoesInAtTheChosenLevel() throws {
        var (p, vid, _) = makeSimpleProject()
        let phone = phone(), camera = camera()
        for op in Recordings.placePhoneAndCamera(phone: phone, camera: camera, placement: .scene, sound: .keepScene,
                                                 at: 6, video: vid, project: p, phoneVolume: 0.4) { try p.apply(op) }
        #expect(p.videos[0].spine.filter { $0.source == phone.id }.allSatisfy { $0.volume == 0.4 })
        let bubble = try #require(p.videos[0].layers.flatMap(\.items).first { if case .media(camera.id, _) = $0.content { true } else { false } })
        #expect(bubble.volume == nil)                                             // the voice stays at 100%
        // On a layer: the phone item's volume.
        var (q, vid2, _) = makeSimpleProject()
        for op in Recordings.placePhoneAndCamera(phone: phone, camera: camera, placement: .layer, sound: .both,
                                                 at: 2, video: vid2, project: q, phoneVolume: 0.25) { try q.apply(op) }
        let item = try #require(q.videos[0].layers.flatMap(\.items).first { if case .media(phone.id, _) = $0.content { true } else { false } })
        #expect(item.volume == 0.25)
        // At 100%, nothing extra.
        let full = Recordings.placePhoneAndCamera(phone: phone, camera: camera, placement: .scene, sound: .keepScene,
                                                  at: 0, video: vid, project: p)
        #expect(!full.contains { if case .setSceneVolume = $0 { true } else { false } })
    }

    @Test func aBackgroundAlreadyChosenIsKept() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.setBackground(vid, .colour("#112233")))
        let ops = Recordings.placePhoneAndCamera(phone: phone(), camera: camera(), placement: .scene, sound: .keepScene,
                                                 at: 0, video: vid, project: p)
        #expect(!ops.contains { if case .setBackground = $0 { true } else { false } })
    }

    @Test func asALayerTheBackgroundIsLeftAlone() throws {
        let (p, vid, _) = makeSimpleProject()
        let ops = Recordings.placePhoneAndCamera(phone: phone(), camera: camera(), placement: .layer, sound: .keepScene,
                                                 at: 2, video: vid, project: p)
        #expect(!ops.contains { if case .setBackground = $0 { true } else { false } })
    }

    @Test func thePhoneTakesItsWordsFromTheCamera() {
        var p = Project(name: "P")
        let phone = phone(), camera = camera()
        p.sources = [phone, camera]
        #expect(Recordings.voiceFile(for: phone, in: p)?.id == camera.id)
        #expect(Recordings.voiceFile(for: camera, in: p) == nil)
    }

    @MainActor @Test func theBackgroundIsUndoableAndBlackMeansNone() throws {
        var (p, vid, _) = makeSimpleProject()
        let editor = Editor(project: p)
        try editor.apply(.setBackground(vid, .blurred), label: "Background")
        #expect(editor.project.videos[0].background == .blurred)
        editor.undo()
        #expect(editor.project.videos[0].background == nil)
        try p.apply(.setBackground(vid, .paper))
        try p.apply(.setBackground(vid, .black))
        #expect(p.videos[0].background == nil && p.videos[0].shownBackground == .black)
    }

    @Test func backgroundsAreReadFromWords() {
        #expect(SceneBackground(key: "Paper") == .paper)
        #expect(SceneBackground(key: "blur") == .blurred)
        #expect(SceneBackground(key: "#ffaa00") == .colour("#FFAA00"))
        #expect(SceneBackground(key: "ffaa00")?.key == "#FFAA00")
        #expect(SceneBackground(key: "sparkly") == nil)
    }

    @Test func aRingIsKeptWhenALayoutIsSavedFromTheBubble() {
        var item = Item(start: .absolute(0), end: .absolute(5), content: .media(SourceID(), speechLocked: false))
        item = CameraLayout.phone.apply(to: item, aspect: 9.0 / 16, canvas: .landscape)
        let saved = CameraLayout.of(item, aspect: 9.0 / 16, canvas: .landscape, name: "Mine")
        #expect(saved.shape == .circle && saved.ring == "#8DB255" && saved.corner == .bottomRight)
        #expect(saved.summary.contains("with a ring"))
    }

    @Test func oldSavedLayoutsWithoutARingStillLoad() throws {
        let json = #"{"name":"Old","show":"bubble","corner":"topLeft","size":0.25,"margin":0.03,"shape":"circle"}"#
        let layout = try JSONDecoder().decode(CameraLayout.self, from: Data(json.utf8))
        #expect(layout.ring == nil && layout.shape == .circle)
    }
}
