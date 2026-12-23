import Foundation
import Testing
@testable import EditorCore

@Suite struct RecordingTests {
    @Test func pausedTimeIsLeftOutOfTheFile() {
        var clock = RecordingClock()
        #expect(clock.fileTime(for: 100) == nil)            // not started
        clock.begin(at: 100)
        #expect(clock.fileTime(for: 103) == 3)
        clock.pause(at: 103)
        #expect(clock.fileTime(for: 104) == nil)            // paused: dropped
        #expect(clock.recorded(at: 105) == 3)
        clock.resume(at: 106)
        #expect(clock.fileTime(for: 106.5) == 3.5)          // carries straight on
        #expect(clock.recorded(at: 108) == 5)
    }

    /// Regression (2026-12-23): resuming a take with the video playing along sets the resume a
    /// moment ahead. Pictures from that moment came out before the last ones in the file, the
    /// writer failed, and the take was lost ("Nothing was recorded").
    @Test func samplesBeforeAResumeSetAheadAreDropped() {
        var clock = RecordingClock()
        clock.begin(at: 100)
        clock.pause(at: 104)                                  // 4 s recorded
        clock.resume(at: 106.15)                              // set ahead of now (106)
        #expect(clock.fileTime(for: 106.05) == nil)           // would be 3.9, before the last picture
        #expect(clock.fileTime(for: 104.5) == nil)            // a late one from the pause
        #expect(abs((clock.fileTime(for: 106.25) ?? 0) - 4.1) < 1e-9)
    }

    func take(_ seconds: Double) -> SourceMedia {
        SourceMedia(name: "Take 1.mov", location: .recorded(relativePath: "recordings/Take 1.mov"),
                    kind: .camera, duration: seconds, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    }

    @Test func intoTheSceneOrAsALayerAndSwitchedAfterwards() throws {
        var (p, vid, _) = makeSimpleProject()
        let rec = take(4)
        for op in Recordings.placeOperations(rec, placement: .scene, sound: .keepScene, at: 6, video: vid, project: p) { try p.apply(op) }
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 19 && Recordings.placement(of: rec.id, in: p.videos[0]) == .scene)
        #expect(r.segments.first { $0.segment.source == rec.id }?.timeline == TimeRange(6, 10))

        // Wrong choice: make it a layer at the same time. The video is 15 s again.
        for op in Recordings.switchOperations(rec, sound: .keepScene, video: vid, project: p) { try p.apply(op) }
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 15 && Recordings.placement(of: rec.id, in: p.videos[0]) == .layer)
        let item = try #require(p.videos[0].layers.flatMap(\.items).first)
        #expect(r.itemTimes[item.id].map { abs($0.start - 6) < 1e-9 && abs($0.duration - 4) < 1e-9 } == true)
        #expect(item.volume == 0)                                         // keeps the scene's sound
        #expect(item.transform.x > 0.6 && item.transform.y > 0.6)         // a bubble, bottom right

        // And back into the scene.
        for op in Recordings.switchOperations(rec, sound: .keepScene, video: vid, project: p) { try p.apply(op) }
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 19)
        #expect(p.videos[0].layers.flatMap(\.items).isEmpty)
    }

    /// A new, empty project (no scenes yet), as when a first take is recorded into it.
    func emptyProject() -> (Project, VideoID) {
        var p = Project(name: "Empty")
        let v = Video(name: "Long-form")
        p.videos = [v]
        return (p, v.id)
    }

    @Test func aTakeIntoAnEmptyVideoBecomesTheSceneEvenWhenALayerWasChosen() throws {
        var (p, vid) = emptyProject()
        let rec = take(700)
        for op in Recordings.placeOperations(rec, placement: .layer, sound: .keepScene, at: 0, video: vid, project: p) { try p.apply(op) }
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 700)
        #expect(Recordings.placement(of: rec.id, in: p.videos[0]) == .scene)
        #expect(p.videos[0].layers.flatMap(\.items).isEmpty)
    }

    @Test func aTakeStrandedOnALayerOfAnEmptyVideoIsRepaired() throws {
        var (p, vid) = emptyProject()
        let rec = take(700)
        // How it was placed before the fix: a muted bubble over nothing.
        try p.apply(.addSource(rec))
        let video = p.videos[0]
        for op in Recordings.layerOperations(rec, sound: .keepScene, span: TimeRange(0, 700), video: video,
                                             resolved: ResolvedVideo(project: p, video: video)) { try p.apply(op) }
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 0)

        for op in Recordings.strandedTakeOperations(project: p) { try p.apply(op) }
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 700)
        #expect(Recordings.placement(of: rec.id, in: p.videos[0]) == .scene)
        #expect(p.videos[0].layers.isEmpty)                     // the emptied "Recordings" layer went too
        #expect(Recordings.strandedTakeOperations(project: p).isEmpty)     // nothing more to do
        _ = vid
    }

    @Test func aTakeOnALayerOverScenesIsLeftAlone() throws {
        var (p, vid, _) = makeSimpleProject()
        for op in Recordings.placeOperations(take(3), placement: .layer, sound: .keepScene, at: 2, video: vid, project: p) { try p.apply(op) }
        #expect(Recordings.strandedTakeOperations(project: p).isEmpty)
    }

    @Test func aRecordedWindowFitsInsideTheFrame() {
        let canvas = Canvas(width: 1920, height: 1080)
        // A whole 16:10 display: the whole frame, as before.
        #expect(Recordings.fitted(aspect: 1800.0 / 2880, canvas: canvas) == Transform(x: 0, y: 0, scale: 1))
        // A tall window (1000×1600): as high as the frame, centred across.
        let tall = Recordings.fitted(aspect: 1.6, canvas: canvas)
        #expect(abs(tall.scale - 1 / (1.6 * 16 / 9)) < 1e-9 && abs(tall.x - (1 - tall.scale) / 2) < 1e-9 && tall.y == 0)
        // A very wide one (3000×800): full width, centred down.
        let wide = Recordings.fitted(aspect: 800.0 / 3000, canvas: canvas)
        #expect(wide.scale == 1 && abs(wide.y - (1 - 800.0 / 3000 * 16 / 9) / 2) < 1e-9)
    }

    @Test func theComputersSoundGoesOnItsOwnLayerOverTheTake() throws {
        var (p, vid, _) = makeSimpleProject()
        let rec = take(4)
        for op in Recordings.placeOperations(rec, placement: .scene, sound: .keepScene, at: 6, video: vid, project: p) { try p.apply(op) }
        let sound = SourceMedia(name: "Take 1 computer sound", location: .recorded(relativePath: "recordings/Take 1 computer sound.m4a"),
                                kind: .audio, duration: 4, fps: 30, pixelWidth: 0, pixelHeight: 0)
        for op in Recordings.computerSoundOperations(sound, at: 6, video: vid, project: p) { try p.apply(op) }
        let layer = try #require(p.videos[0].layers.first { $0.name == Recordings.computerSoundLayer })
        #expect(layer.kind == .sound && layer.items.count == 1)
        let r = ResolvedVideo(project: p, video: p.videos[0])
        let span = try #require(r.itemTimes[layer.items[0].id])
        #expect(abs(span.start - 6) < 1e-9 && abs(span.duration - 4) < 1e-9)  // exactly over the take
        #expect(layer.items[0].volume == nil)                               // full volume

        // A second take later reuses the layer; one at the same time gets another.
        let later = SourceMedia(name: "b", location: .recorded(relativePath: "b.m4a"), kind: .audio, duration: 2, fps: 30, pixelWidth: 0, pixelHeight: 0)
        for op in Recordings.computerSoundOperations(later, at: 12, video: vid, project: p) { try p.apply(op) }
        let same = SourceMedia(name: "c", location: .recorded(relativePath: "c.m4a"), kind: .audio, duration: 2, fps: 30, pixelWidth: 0, pixelHeight: 0)
        for op in Recordings.computerSoundOperations(same, at: 7, video: vid, project: p) { try p.apply(op) }
        let layers = p.videos[0].layers.filter { $0.name == Recordings.computerSoundLayer }
        #expect(layers.count == 2 && layers[0].items.count == 2)
    }

    @Test func aLayerWithTheRecordingsSoundMutesTheScene() throws {
        var (p, vid, _) = makeSimpleProject()
        for op in Recordings.placeOperations(take(3), placement: .layer, sound: .recording, at: 2, video: vid, project: p) { try p.apply(op) }
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 15)
        #expect(r.segments.contains { $0.segment.volume == 0 && $0.timeline == TimeRange(2, 5) })
    }
}

@Suite struct ScreenRecordingTests {
    func media(_ name: String, _ kind: SourceKind, _ seconds: Double) -> SourceMedia {
        SourceMedia(name: name, location: .recorded(relativePath: "recordings/\(name).mov"), kind: kind,
                    duration: seconds, fps: 30, pixelWidth: kind == .screen ? 3456 : 1920, pixelHeight: kind == .screen ? 2234 : 1080)
    }

    @Test func screenIntoTheSceneWithTheCameraAsABubble() throws {
        var (p, vid, _) = makeSimpleProject()
        let screen = media("Take 1 screen", .screen, 5), camera = media("Take 1 camera", .camera, 5)
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: camera, placement: .scene, sound: .keepScene,
                                                  at: 6, video: vid, project: p) { try p.apply(op) }
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 20)
        #expect(r.segments.first { $0.segment.source == screen.id }?.timeline == TimeRange(6, 11))
        let bubble = try #require(p.videos[0].layers.flatMap(\.items).first { if case .media(camera.id, _) = $0.content { true } else { false } })
        #expect(r.itemTimes[bubble.id].map { abs($0.start - 6) < 1e-9 && abs($0.duration - 5) < 1e-9 } == true)
        #expect(bubble.volume == nil)                                   // the bubble plays the microphone
        #expect(bubble.transform.scale == 0.3 && bubble.transform.x > 0.6)
    }

    @Test func screenAsALayerPutsTheCameraInFrontOfIt() throws {
        var (p, vid, _) = makeSimpleProject()
        let screen = media("Take 2 screen", .screen, 4), camera = media("Take 2 camera", .camera, 4)
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: camera, placement: .layer, sound: .keepScene,
                                                  at: 3, video: vid, project: p) { try p.apply(op) }
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 15)
        let layers = p.videos[0].layers
        #expect(layers.count == 2)                                      // screen behind, camera in front
        if case .media(let id, _) = layers[0].items[0].content { #expect(id == screen.id) }
        if case .media(let id, _) = layers[1].items[0].content { #expect(id == camera.id) }
        #expect(layers[0].items[0].transform == Transform(x: 0, y: 0, scale: 1))
        #expect(layers.allSatisfy { $0.items[0].volume == 0 })          // the scene's sound is kept
    }
}

@Suite struct OverPlaybackTests {
    @Test func aScreenShareFollowsTheSpeechItWasRecordedAgainst() throws {
        var (p, vid, words) = makeSimpleProject()
        // Recorded over 3–9 s of the video (words 2–5), 6 s long.
        let share = SourceMedia(name: "Take 1", location: .recorded(relativePath: "recordings/Take 1.mov"),
                                kind: .screen, duration: 6, fps: 30, pixelWidth: 2880, pixelHeight: 1800)
        for op in Recordings.placeOverPlayback(share, start: 3, withSound: false, video: vid, project: p) { try p.apply(op) }
        var r = ResolvedVideo(project: p, video: p.videos[0])
        let item = try #require(p.videos[0].layers.flatMap(\.items).first)
        #expect(item.speechSync?.count == 1 && item.volume == 0 && item.transform.scale == 1)
        #expect(r.itemTimes[item.id] == TimeRange(3, 9))
        #expect(r.lockedPieces[item.id]?.map(\.recordingStart) == [0])

        // Cut word 3 (4.5–5.5 s, plus its pause) under it: the matching screen footage goes too.
        try p.apply(.deleteWords(vid, from: words[3].id, through: words[3].id))
        r = ResolvedVideo(project: p, video: p.videos[0])
        let pieces = try #require(r.lockedPieces[item.id])
        #expect(pieces.count == 2)
        let shown = pieces.reduce(0) { $0 + $1.timeline.duration }
        #expect(shown < 6 && abs(pieces[1].timeline.start - pieces[0].timeline.end) < 1e-9)   // no gap
        #expect(pieces[1].recordingStart > pieces[0].recordingStart + pieces[0].timeline.duration)  // skips the cut footage

        // Unlocked: an ordinary item where it is, starting at the same frame of the recording.
        let free = Recordings.unlocked(item, resolved: r)
        #expect(free.speechSync == nil && free.mediaOffset == nil)
    }
}

@MainActor @Suite struct VoiceoverTests {
    private func voice(_ seconds: Double) -> SourceMedia {
        SourceMedia(name: "Take 1 voice", location: .recorded(relativePath: "recordings/Take 1 voice.m4a"),
                    kind: .audio, duration: seconds, fps: 30, pixelWidth: 0, pixelHeight: 0)
    }

    @Test func goesOnAVoiceoverLayerAndLowersTheFootage() throws {
        var (p, vid, _) = makeSimpleProject()
        let before = ResolvedVideo(project: p, video: p.videos[0]).duration
        for op in Recordings.voiceoverOperations(voice(3), at: 2, footageVolume: 0.3, video: vid, project: p) { try p.apply(op) }
        let layer = try #require(p.videos[0].layers.first { $0.name == Recordings.voiceoverLayer })
        #expect(layer.kind == .sound && layer.items.count == 1)
        let r = ResolvedVideo(project: p, video: p.videos[0])
        let span = try #require(r.itemTimes[layer.items[0].id])
        #expect(abs(span.start - 2) < 1e-9 && abs(span.duration - 3) < 1e-9)
        #expect(abs(r.duration - before) < 1e-9)                            // the video's timing is unchanged
        // The footage is at 30% under the voiceover, and full volume elsewhere.
        for placed in r.segments {
            let mid = placed.timeline.start + placed.timeline.duration / 2
            #expect(placed.segment.volume == (span.contains(mid) ? 0.3 : nil))
        }
    }

    @Test func keepingTheFootageSoundLeavesItAlone() throws {
        var (p, vid, _) = makeSimpleProject()
        for op in Recordings.voiceoverOperations(voice(3), at: 2, footageVolume: nil, video: vid, project: p) { try p.apply(op) }
        #expect(p.videos[0].spine.allSatisfy { $0.volume == nil })
    }
}

@MainActor @Suite struct TakeCompanionTests {
    private func files() -> (SourceMedia, SourceMedia, SourceMedia) {
        let screen = SourceMedia(name: "Take 7 screen", location: .recorded(relativePath: "recordings/Take 7 screen.mov"),
                                 kind: .screen, duration: 8, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let camera = SourceMedia(name: "Take 7 camera", location: .recorded(relativePath: "recordings/Take 7 camera.mov"),
                                 kind: .camera, duration: 8, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let sound = SourceMedia(name: "Take 7 computer sound", location: .recorded(relativePath: "recordings/Take 7 computer sound.m4a"),
                                kind: .audio, duration: 8, fps: 30, pixelWidth: 0, pixelHeight: 0)
        return (screen, camera, sound)
    }

    /// The screen goes in after the first recording (15 s); then that recording is cut away
    /// entirely. The camera and computer sound must still play with the screen (now at 0:00).
    @Test func cameraAndComputerSoundStayWithTheScreenWhenTheSceneBeforeGoes() throws {
        var (p, vid, _) = makeSimpleProject()
        let (screen, camera, sound) = files()
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: camera, placement: .scene, sound: .both,
                                                  at: 15, video: vid, project: p) { try p.apply(op) }
        for op in Recordings.computerSoundOperations(sound, at: 15, take: screen.id, video: vid, project: p) { try p.apply(op) }
        try p.apply(.deleteRange(vid, TimeRange(0, 15)))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - 8) < 1e-6)
        for item in p.videos[0].layers.flatMap(\.items) {
            let t = try #require(r.itemTimes[item.id])
            #expect(abs(t.start) < 1e-6 && abs(t.end - 8) < 1e-6)
        }
    }

    /// Cutting the take cuts its computer sound too; the sound can also be split on its own
    /// (S), and its halves still follow the take.
    @Test func aTakesComputerSoundFollowsCutsAndCanBeSplit() throws {
        var (p, vid, _) = makeSimpleProject()
        let (screen, _, sound) = files()
        p.sources += [screen, sound]
        p.videos[0].spine.append(Segment(source: screen.id, range: TimeRange(0, 8)))   // the take, at 15 s
        for op in Recordings.computerSoundOperations(sound, at: 15, take: screen.id, video: vid, project: p) { try p.apply(op) }
        // Cut 2–3 s of the take (timeline 17–18).
        try p.apply(.deleteRange(vid, TimeRange(17, 18)))
        var r = ResolvedVideo(project: p, video: p.videos[0])
        let item = try #require(p.videos[0].layers.first?.items.first)
        let pieces = try #require(r.lockedPieces[item.id])
        #expect(pieces.count == 2)
        #expect(abs(pieces[0].timeline.end - 17) < 1e-6 && abs(pieces[1].recordingStart - 3) < 1e-6)
        // Split at 20 s (6 s into the recording) and delete what's after: the take stays.
        let spine = p.videos[0].spine
        #expect(r.split(item, at: 15.02) == nil)                      // nothing before it
        let (a, b) = try #require(r.split(item, at: 20))
        let layer = try #require(p.videos[0].layers.first).id
        try p.apply(.updateItem(vid, a)); try p.apply(.insertItem(vid, layer, b))
        try p.apply(.deleteItems(vid, [b.id]))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(p.videos[0].spine == spine)
        let left = try #require(r.itemTimes[a.id])
        #expect(abs(left.start - 15) < 1e-6 && abs(left.end - 20) < 1e-6)
        // The half that's left still follows the take: cut 0–1 s of it, and it starts 1 s in.
        try p.apply(.deleteRange(vid, TimeRange(15, 16)))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs((r.lockedPieces[a.id]?.first?.recordingStart ?? 0) - 1) < 1e-6)
    }

    /// Copying a piece of a take (split out with S) copies the camera and computer sound
    /// locked to it for just that stretch, so pasting it elsewhere brings them along.
    @Test func copyingAPieceOfATakeBringsItsCameraAndComputerSound() throws {
        var (p, vid, _) = makeSimpleProject()
        let (screen, camera, sound) = files()
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: camera, placement: .scene, sound: .both,
                                                  at: 15, video: vid, project: p) { try p.apply(op) }
        for op in Recordings.computerSoundOperations(sound, at: 15, take: screen.id, video: vid, project: p) { try p.apply(op) }
        // The piece 2–5 s into the take (timeline 17–20) as a scene of its own.
        try p.apply(.split(vid, at: 17)); try p.apply(.split(vid, at: 20))
        var r = ResolvedVideo(project: p, video: p.videos[0])
        let piece = try #require(r.segments.first { abs($0.timeline.start - 17) < 1e-6 }).segment.id
        let copied = try #require(Fragment(items: [ItemID](), scenes: [piece], resolved: r, project: p))
        #expect(copied.scenes.count == 1)
        #expect(copied.parts.count == 2)                       // the camera and the computer sound
        for part in copied.parts {
            #expect(part.start == 0 && abs(part.length - 3) < 1e-6)
            #expect(part.item.speechSync == nil && abs((part.item.mediaOffset ?? 0) - 2) < 1e-6)
        }
        // Pasted at the start: the scene and both bits play there together, 2 s into their files.
        let paste = copied.pasteOperations(into: p, video: vid, at: 0)
        for op in paste.ops { try p.apply(op) }
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.segments[0].segment.range == TimeRange(2, 5))
        for id in paste.items {
            let t = try #require(r.itemTimes[id])
            #expect(abs(t.start) < 1e-6 && abs(t.end - 3) < 1e-6)
        }
        // The originals are still locked to the take, now 3 s later.
        let locked = p.videos[0].layers.flatMap(\.items).filter { $0.speechSync != nil }
        #expect(locked.count == 2)
        for item in locked { #expect(abs((r.itemTimes[item.id]?.start ?? 0) - 18) < 1e-6) }
    }

    /// Background blur on a camera take on a layer stays on through edits: it's kept when the
    /// take is cut or split, and project files from before it existed still open.
    @Test func aLockedCameraTakeKeepsItsBlur() throws {
        var (p, vid, _) = makeSimpleProject()
        let (screen, camera, sound) = files()
        for op in Recordings.placeScreenAndCamera(screen: screen, camera: camera, placement: .scene, sound: .both,
                                                  at: 15, video: vid, project: p) { try p.apply(op) }
        var item = try #require(p.videos[0].layers.flatMap(\.items).first { item in
            if case .media(let id, _) = item.content { id == camera.id } else { false }
        })
        #expect(item.speechSync != nil)
        item.blur = Blur(radius: 20)
        try p.apply(.updateItem(vid, item))
        try p.apply(.deleteRange(vid, TimeRange(17, 18)))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        let blurred = try #require(p.videos[0].item(item.id)?.item)
        #expect(blurred.blur?.radius == 20 && blurred.speechSync != nil)
        let (a, b) = try #require(r.split(blurred, at: 20))
        #expect(a.blur == blurred.blur && b.blur == blurred.blur)
        // An item saved without the field reads as "no blur".
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(blurred)) as! [String: Any]
        json["blur"] = nil
        let old = try JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.blur == nil)
    }

    @Test func aScreenTakeGetsItsCamerasWords() throws {
        var (p, vid, _) = makeSimpleProject()
        let (screen, camera, sound) = files()
        p.sources += [screen, camera, sound]
        let spoken = [Word(text: "Ahoj", range: TimeRange(1, 1.5), language: .cs, paragraphStart: true),
                      Word(text: "Prague", range: TimeRange(2, 2.6), language: .en)]
        p.transcripts.append(Transcript(source: camera.id, words: spoken))
        #expect(Recordings.voiceFile(for: screen, in: p)?.id == camera.id)
        #expect(Recordings.voiceFile(for: camera, in: p) == nil)
        let needing = Recordings.screenTakesNeedingWords(p)
        #expect(needing.count == 1 && needing[0].take == screen.id)
        p.setTranscript(Recordings.borrowedTranscript(for: screen.id, from: needing[0].camera))
        try p.apply(.insertScene(vid, Segment(source: screen.id, range: TimeRange(0, 8)), at: 15))
        let words = try #require(p.transcript(for: screen.id)).words
        #expect(words.map(\.text) == ["Ahoj", "Prague"] && words[1].range == TimeRange(2, 2.6))
        #expect(Set(words.map(\.id)).isDisjoint(with: spoken.map(\.id)))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs((r.wordTimes[words[1].id]?.start ?? 0) - 17) < 1e-6)       // plays in the screen scene
        #expect(Recordings.screenTakesNeedingWords(p).isEmpty)
    }

    /// A take placed the old way (attached to the word before it) is put back on opening.
    @Test func reattachingPutsADriftedCameraBack() throws {
        var (p, vid, words) = makeSimpleProject()
        let (screen, camera, _) = files()
        p.sources += [screen, camera]
        try p.apply(.insertScene(vid, Segment(source: screen.id, range: TimeRange(0, 8)), at: 15))
        var layer = Layer(name: "Recordings", kind: .video)
        let old = Item(start: .word(words[9].id, edge: .start, offset: 1.5), end: .word(words[9].id, edge: .start, offset: 9.5),
                       content: .media(camera.id, speechLocked: false))
        layer.items = [old]
        try p.apply(.addLayer(vid, layer))
        #expect(Recordings.reattachOperations(project: p).isEmpty)            // still in the right place
        try p.apply(.deleteRange(vid, TimeRange(0, 15)))                       // the scene before goes
        let ops = Recordings.reattachOperations(project: p)
        #expect(ops.count == 1)
        for op in ops { try p.apply(op) }
        let t = try #require(ResolvedVideo(project: p, video: p.videos[0]).itemTimes[old.id])
        #expect(abs(t.start) < 1e-6 && abs(t.end - 8) < 1e-6)
        #expect(Recordings.reattachOperations(project: p).isEmpty)
    }
}
