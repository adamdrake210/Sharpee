import Foundation
import Testing
@testable import EditorCore

@Suite struct SceneTests {
    @Test func splitStartsAScene() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        let v = p.videos[0]
        #expect(v.spine.count == 2)
        #expect(v.spine[1].startsScene)
        #expect(v.startsScene(1))
        #expect(ResolvedVideo(project: p, video: v).sceneStarts == [1])
        // Splitting on the same spot again changes nothing.
        try p.apply(.split(vid, at: 6))
        #expect(p.videos[0].spine.count == 2)
    }

    @Test func cuttingTheFirstWordsOfASceneKeepsTheScene() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))                     // scene 2 starts at w4 (6.0)
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, Transition(duration: 0.6)))
        try p.apply(.deleteWords(vid, from: words[4].id, through: words[4].id))
        let v = p.videos[0]
        #expect(v.spine.count == 2)
        #expect(v.spine[1].startsScene)
        #expect(v.spine[1].transition?.duration == 0.6)
        #expect(v.spine[1].range.start == 7.5)              // w5
    }

    @Test func cuttingInsideASceneDoesNotStartAnother() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.deleteWords(vid, from: words[6].id, through: words[6].id))
        let v = p.videos[0]
        #expect(v.spine.count == 3)
        #expect(v.spine.map(\.startsScene) == [false, true, false])
    }

    @Test func cuttingAWholeSceneStartHandsItOn() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        // Cut w5 (inside scene 2), then all of scene 2's first piece (w4 and its pause).
        try p.apply(.deleteWords(vid, from: words[5].id, through: words[5].id))
        #expect(p.videos[0].spine[1].range == TimeRange(6, 7.5))
        try p.apply(.deleteRange(vid, TimeRange(6, 7.5)))
        let v = p.videos[0]
        #expect(v.spine.map(\.startsScene) == [false, true])
        #expect(v.spine[1].range.start == 9)                // w6
    }

    @Test func joinUndoesASplit() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.joinScenes(vid, p.videos[0].spine[1].id))
        #expect(p.videos[0].spine.count == 1)
        #expect(p.videos[0].spine[0].range == TimeRange(0, 15))
    }

    /// The simple project (a.mov, 0–15 s) plus a second take, b.mov (0–4 s), after it.
    private func twoTakes() throws -> (Project, VideoID) {
        var (p, vid, _) = makeSimpleProject()
        let other = SourceMedia(name: "b.mov", location: .referenced(path: "/b.mov", bookmark: nil),
                                kind: .camera, duration: 4, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        try p.apply(.appendMedia(vid, other))
        return (p, vid)
    }

    @Test func scenesFromDifferentTakesJoin() throws {
        var (p, vid) = try twoTakes()
        try p.apply(.setSceneVolume(vid, p.videos[0].spine[0].id, 0))    // e.g. a muted intro
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, Transition(kind: .crossZoom)))
        #expect(p.videos[0].startsScene(1))
        try p.apply(.joinScenes(vid, p.videos[0].spine[1].id))
        let v = p.videos[0]
        #expect(v.spine.count == 2)                          // still two takes…
        #expect(!v.startsScene(1))                           // …in one scene
        #expect(v.scene(containing: 0) == 0..<2)
        #expect(v.spine[1].transition == nil)
        #expect(v.spine[1].volume == nil)                    // the take keeps its own sound
        #expect(ResolvedVideo(project: p, video: v).transitions.isEmpty)
        // A scene setting from now on covers both takes.
        try p.apply(.setSceneZoom(vid, v.spine[1].id, Zoom(amount: 1.3)))
        #expect(p.videos[0].spine.map { $0.zoom?.amount } == [1.3, 1.3])
    }

    @Test func splittingAJoinedTakeApartStartsASceneAgain() throws {
        var (p, vid) = try twoTakes()
        try p.apply(.joinScenes(vid, p.videos[0].spine[1].id))
        try p.apply(.split(vid, at: 15))                     // where take b starts
        #expect(p.videos[0].startsScene(1))
        #expect(!p.videos[0].spine[1].joinsScene)
    }

    @Test func cuttingTheStartOfAJoinedTakeKeepsTheJoin() throws {
        var (p, vid) = try twoTakes()
        try p.apply(.joinScenes(vid, p.videos[0].spine[1].id))
        try p.apply(.deleteRange(vid, TimeRange(15, 16)))    // b's first second
        let v = p.videos[0]
        #expect(v.spine.count == 2)
        #expect(v.spine[1].range.start == 1)
        #expect(!v.startsScene(1))
    }

    @Test func projectsFromBeforeJoiningTakesStillOpen() throws {
        let (p, _) = try twoTakes()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p.videos[0].spine[1])) as! [String: Any]
        json.removeValue(forKey: "joinsScene")
        let old = try JSONDecoder().decode(Segment.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!old.joinsScene)
    }

    @Test func crossfadeIsCentredOnTheCut() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.deleteWords(vid, from: words[4].id, through: words[4].id))   // a real cut at the scene start
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, Transition(duration: 0.5)))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.transitions.count == 1)
        #expect(r.transitions[0].cut == 6)
        #expect(r.transitions[0].window == TimeRange(5.75, 6.25))
        #expect(r.duration == 13.5)                         // a crossfade doesn't shorten the video
    }

    @Test func crossfadeIsShortenedAtTheStartOfARecording() throws {
        var (p, vid, _) = makeSimpleProject()
        let other = SourceMedia(name: "b.mov", location: .referenced(path: "/b.mov", bookmark: nil),
                                kind: .camera, duration: 4, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        try p.apply(.appendMedia(vid, other))
        let v = p.videos[0]
        #expect(v.startsScene(1))                           // a new recording is a new scene
        try p.apply(.setTransition(vid, v.spine[1].id, Transition(duration: 1)))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        // Nothing before b.mov's start and nothing after a.mov's end: no fade possible.
        #expect(r.transitions.isEmpty)
    }

    @Test func oldSplitsBecomeScenes() throws {
        var (p, _, _) = makeSimpleProject()
        let s = p.videos[0].spine[0]
        var a = s, b = s
        a.range.end = 6; b.id = SegmentID(); b.range.start = 6
        p.videos[0].spine = [a, b]
        p.schemaVersion = 1
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        var migrated = back
        migrated.migrate()
        #expect(migrated.videos[0].spine[1].startsScene)
        #expect(migrated.schemaVersion == Project.currentSchemaVersion)
    }

    @Test func insertingABlankSceneAtASplit() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.insertBlankScene(vid, at: 6, duration: 3))
        let v = p.videos[0]
        #expect(v.spine.count == 3)
        #expect(p.source(v.spine[1].source)?.isBlank == true)
        #expect(v.spine.map(\.startsScene) == [false, true, true])
        let r = ResolvedVideo(project: p, video: v)
        #expect(r.duration == 18)
        #expect(r.wordTimes[words[4].id]?.start == 9)       // w4 moved 3 s later
        // A second blank scene reuses the same blank source.
        try p.apply(.insertBlankScene(vid, at: 0, duration: 2))
        #expect(p.sources.filter(\.isBlank).count == 1)
        #expect(p.videos[0].spine.map(\.startsScene) == [false, true, true, true])
    }

    /// A scene put in at the very start moves everything after it later: items attached to
    /// words follow the speech anyway, and items and markers at fixed times move with them, so
    /// e.g. a voiceover in fixed-time pieces stays in sync.
    @Test func insertingASceneAtTheStartMovesFixedTimeItemsToo() throws {
        var (p, vid, words) = makeSimpleProject()
        let layer = Layer(name: "Titles", kind: .title)
        try p.apply(.addLayer(vid, layer))
        let fixed = Item(start: .absolute(0), end: .absolute(4), content: .title(text: "Fixed", style: "x"))
        let spoken = Item(start: .word(words[2].id, edge: .start, offset: 0), end: .absolute(9),
                          content: .title(text: "Spoken", style: "x"))
        for item in [fixed, spoken] { try p.apply(.insertItem(vid, layer.id, item)) }
        try p.apply(.addMarker(vid, Marker(at: .absolute(5), note: "here")))
        var r = ResolvedVideo(project: p, video: p.videos[0])
        let spokenStart = try #require(r.itemTimes[spoken.id]).start

        try p.apply(.insertBlankScene(vid, at: 0, duration: 3))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.itemTimes[fixed.id] == TimeRange(3, 7))
        #expect(r.itemTimes[spoken.id] == TimeRange(spokenStart + 3, 12))
        #expect(r.placedMarkers.first?.time == 8)
        // Inserting at a split: only what's at or after it moves.
        try p.apply(.insertBlankScene(vid, at: 3, duration: 2))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.itemTimes[fixed.id] == TimeRange(5, 9))
        try p.apply(.insertBlankScene(vid, at: 10, duration: 1))     // after "Fixed" ends
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.itemTimes[fixed.id] == TimeRange(5, 9))
    }

    /// A title's box width is the title's own: its look carries it for drawing, but it isn't
    /// saved into the style (so saving or sharing the style doesn't spread it).
    @Test func aTitlesBoxWidthIsItsOwn() throws {
        var item = Item(start: .absolute(0), end: .absolute(2), content: .title(text: "Hello there", style: "Wide bar"))
        #expect(item.titleLook?.boxWidth == nil)
        item.titleWidth = 0.3
        #expect(item.titleLook?.boxWidth == 0.3)
        var look = try #require(item.titleLook)
        item.setTitleLook(look)
        #expect(item.titleStyle?.boxWidth == nil && item.titleLook?.boxWidth == 0.3)
        look.boxWidth = 0.5
        let saved = try JSONDecoder().decode(TitleStyle.self, from: JSONEncoder().encode(look))
        #expect(saved.boxWidth == nil)
        let back = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(back.titleWidth == 0.3)
    }

    @Test func insertingABlankSceneMidSceneSplitsIt() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.insertBlankScene(vid, at: 4, duration: 1))
        let v = p.videos[0]
        #expect(v.spine.count == 3)
        #expect(v.spine[0].range == TimeRange(0, 4))
        #expect(v.spine[2].range == TimeRange(4, 15))
        #expect(v.spine.map(\.startsScene) == [false, true, true])
    }

    @Test func libraryClipReplacesABlankScene() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.insertBlankScene(vid, at: 6, duration: 3))
        let blankID = p.videos[0].spine[1].id
        let intro = SourceMedia(name: "intro.mp4", location: .referenced(path: "/intro.mp4", bookmark: nil),
                                kind: .camera, duration: 6.5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        try p.apply(.addSource(intro))
        try p.apply(.replaceScene(vid, blankID, Segment(source: intro.id, range: TimeRange(0, 6.5))))
        let v = p.videos[0]
        #expect(v.spine.count == 3)
        #expect(v.spine[1].source == intro.id)
        #expect(v.spine.map(\.startsScene) == [false, true, true])
        #expect(ResolvedVideo(project: p, video: v).duration == 21.5)
    }

    @Test func libraryClipInsertedAsAScene() throws {
        var (p, vid, _) = makeSimpleProject()
        let intro = SourceMedia(name: "intro.mp4", location: .referenced(path: "/intro.mp4", bookmark: nil),
                                kind: .camera, duration: 6.5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        try p.apply(.addSource(intro))
        try p.apply(.insertScene(vid, Segment(source: intro.id, range: TimeRange(0, 6.5)), at: 0))
        let v = p.videos[0]
        #expect(v.spine.first?.source == intro.id)
        #expect(v.spine.map(\.startsScene) == [false, true])
    }
}

@Suite struct SceneLookTests {
    /// Scene 2 (from 6 s) with a cut inside it, so it has two pieces.
    private func twoPieceScene() throws -> (Project, VideoID) {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.deleteWords(vid, from: words[6].id, through: words[6].id))
        return (p, vid)
    }

    @Test func volumeAppliesToTheWholeScene() throws {
        var (p, vid) = try twoPieceScene()
        try p.apply(.setSceneVolume(vid, p.videos[0].spine[2].id, 0.4))
        #expect(p.videos[0].spine.map(\.volume) == [nil, 0.4, 0.4])
        // 100% is stored as "no change".
        try p.apply(.setSceneVolume(vid, p.videos[0].spine[1].id, 1))
        #expect(p.videos[0].spine.map(\.volume) == [nil, nil, nil])
    }

    @Test func muteAndRestorePartOfAClip() throws {
        var (p, vid, _) = makeSimpleProject()
        let before = p.videos[0].spine
        let duration = ResolvedVideo(project: p, video: p.videos[0]).duration
        try p.apply(.setRangeVolume(vid, TimeRange(3, 5), 0))
        var v = p.videos[0]
        #expect(v.spine.map(\.volume) == [nil, 0, nil])
        #expect(!v.spine.contains { $0.startsScene })               // not new scenes
        let r = ResolvedVideo(project: p, video: v)
        #expect(r.duration == duration)                               // nothing cut
        #expect(abs(r.segments[1].timeline.start - 3) < 1e-9 && abs(r.segments[1].timeline.end - 5) < 1e-9)
        // Back to 100%: the pieces join up again.
        try p.apply(.setRangeVolume(vid, TimeRange(3, 5), 1))
        v = p.videos[0]
        #expect(v.spine.count == before.count && v.spine[0].range == before[0].range)
    }

    @Test func zoomAppliesToTheWholeScene() throws {
        var (p, vid) = try twoPieceScene()
        try p.apply(.setSceneZoom(vid, p.videos[0].spine[2].id, Zoom(amount: 1.2)))
        #expect(p.videos[0].spine.map { $0.zoom?.amount } == [nil, 1.2, 1.2])
        try p.apply(.setSceneZoom(vid, p.videos[0].spine[1].id, nil))
        #expect(p.videos[0].spine.allSatisfy { $0.zoom == nil })
    }

    @Test func kenBurnsSpansTheWholeScene() throws {
        var (p, vid) = try twoPieceScene()
        try p.apply(.setKenBurns(vid, p.videos[0].spine[1].id, KenBurns(kind: .zoomIn)))
        let v = p.videos[0]
        #expect(v.spine[0].kenBurns == nil && v.spine[2].kenBurns?.kind == .zoomIn)
        let r = ResolvedVideo(project: p, video: v)
        #expect(r.sceneTime(of: 1) == r.sceneTime(of: 2))
        #expect(r.sceneTime(of: 1).start == r.segments[1].timeline.start)
        #expect(r.sceneTime(of: 2).end == r.segments[2].timeline.end)
    }

    @Test func kenBurnsFrames() {
        let zoom = KenBurns(kind: .zoomIn, amount: 1.2)
        #expect(zoom.frame(at: 0).scale == 1)
        #expect(abs(zoom.frame(at: 1).scale - 1.2) < 1e-9)
        let pan = KenBurns(kind: .panRight)
        #expect(pan.frame(at: 0).focusX == 0 && pan.frame(at: 1).focusX == 1)
        #expect(KenBurns(kind: .panUp).frame(at: 0).focusY == 1)
    }

    @Test func oldSegmentsDecodeWithoutTheNewKeys() throws {
        let json = #"{"id":"\#(UUID().uuidString)","source":"\#(UUID().uuidString)","range":{"start":0,"end":1}}"#
        let s = try JSONDecoder().decode(Segment.self, from: Data(json.utf8))
        #expect(s.volume == nil && s.kenBurns == nil)
    }

    @Test func titleAnimations() {
        // Fully shown in the middle; hidden at the very start (fade) and end.
        let mid = TextAnimation.state(at: 2, length: 4, in: .pop, out: .fade)
        #expect(mid.opacity == 1 && mid.scale == 1 && mid.rise == 0)
        #expect(TextAnimation.state(at: 0, length: 4, in: .fade, out: nil).opacity == 0)
        #expect(TextAnimation.state(at: 4, length: 4, in: nil, out: .fade).opacity == 0)
        #expect(TextAnimation.state(at: 0, length: 4, in: .pop, out: nil).scale < 1)
        #expect(TextAnimation.state(at: 0, length: 4, in: .slide, out: nil).rise < 0)
        // No animation: always fully shown.
        #expect(TextAnimation.state(at: 0, length: 4, in: nil, out: nil).opacity == 1)
    }
}

@MainActor @Suite struct BackgroundBlurTests {
    @Test func oneSceneOrAllScenes() throws {
        let (p, videoID, _) = makeSimpleProject()
        let editor = Editor(project: p)
        // Two scenes from the same recording.
        try editor.apply(.split(videoID, at: 2), label: "Split")
        let spine = { editor.project.video(videoID)!.spine }
        let first = spine()[0].id
        try editor.apply(.setSceneBlur(videoID, first, Blur(radius: 15)), label: "Blur")
        #expect(spine()[0].blur?.radius == 15)
        #expect(spine().dropFirst().allSatisfy { $0.blur == nil })
        // Too strong is held to the most.
        try editor.apply(.setAllScenesBlur(videoID, Blur(radius: 100)), label: "Blur all")
        #expect(spine().allSatisfy { $0.blur?.radius == Blur.radii.upperBound })
        try editor.apply(.setSceneBlur(videoID, first, nil), label: "No blur")
        #expect(spine()[0].blur == nil && spine()[1].blur != nil)
        try editor.apply(.setAllScenesBlur(videoID, nil), label: "No blur anywhere")
        #expect(spine().allSatisfy { $0.blur == nil })
        editor.undo()
        #expect(spine()[1].blur != nil)
    }

    @Test func allScenesSkipsScreenRecordings() throws {
        var (p, videoID, _) = makeSimpleProject()
        p.sources[0].kind = .screen
        let editor = Editor(project: p)
        try editor.apply(.setAllScenesBlur(videoID, Blur()), label: "Blur all")
        #expect(editor.project.video(videoID)!.spine.allSatisfy { $0.blur == nil })
    }
}

@Suite struct PlacementTests {
    @Test func cornersKeepTheSameMarginInPixels() {
        let canvas = Canvas.landscape
        // A square logo, 15% of the width (288 px of 1920) in the bottom-right corner.
        let t = Placement.bottomRight.transform(scale: 0.15, aspect: 1, canvas: canvas)
        let w = Double(canvas.width), h = Double(canvas.height)
        let right = w - (t.x + t.scale) * w, bottom = h - (t.y * h + t.scale * w)
        #expect(abs(right - 0.03 * w) < 0.01 && abs(bottom - 0.03 * w) < 0.01)
        #expect(Placement.topLeft.transform(scale: 0.2, aspect: 0.5, canvas: canvas).x == 0.03)
        #expect(Placement.fullScreen.transform(scale: 0.2, aspect: 1, canvas: canvas) == Transform(x: 0, y: 0, scale: 1))
    }
}

@Suite struct ResizeTests {
    // A square logo on a 16:9 frame: height in frame fractions = width × 16/9.
    let aspect = 16.0 / 9
    let logo = Transform(x: 0.8, y: 0.6, scale: 0.15)

    func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func dragTheTopLeftCornerOutKeepsTheBottomRightCorner() {
        let t = logo.resized(handle: 0, dx: -0.05, dy: 0, aspect: aspect)
        #expect(close(t.scale, 0.2))
        #expect(close(t.x + t.scale, logo.x + logo.scale))                          // right edge stays
        #expect(close(t.y + t.scale * aspect, logo.y + logo.scale * aspect))        // bottom edge stays
    }

    @Test func sideHandlesKeepTheShapeAndTheOppositeSide() {
        let right = logo.resized(handle: 4, dx: 0.05, dy: 0.3, aspect: aspect)     // up/down ignored
        #expect(close(right.scale, 0.2) && close(right.x, logo.x))
        #expect(close(right.y + right.scale * aspect / 2, logo.y + logo.scale * aspect / 2))  // stays centred vertically
        let bottom = logo.resized(handle: 6, dx: 0, dy: -aspect * 0.05, aspect: aspect)  // drag up: smaller
        #expect(close(bottom.scale, 0.1) && close(bottom.y, logo.y))
    }

    @Test func neverSmallerThanATinyMinimum() {
        #expect(logo.resized(handle: 7, dx: -1, dy: -1, aspect: aspect).scale == 0.03)
    }
}

@Suite struct ShortTests {
    @Test func aShortPlaysTheChosenStretchesOfTheEditedLongForm() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.deleteWords(vid, from: words[1].id, through: words[1].id))   // a cut in the long-form
        let titles = Layer(name: "Titles", kind: .title)
        let inside = Item(start: .word(words[3].id, edge: .start, offset: 0), end: .word(words[3].id, edge: .end, offset: 0),
                          content: .title(text: "In", style: "Bold"))
        let outside = Item(start: .word(words[8].id, edge: .start, offset: 0), end: .word(words[8].id, edge: .end, offset: 0),
                           content: .title(text: "Out", style: "Bold"))
        let music = Layer(name: "Music", kind: .music, items: [Item(start: .absolute(0), end: .absolute(12), content: .sound(name: "bed"))])
        try p.apply(.addLayer(vid, titles)); try p.apply(.addLayer(vid, music))
        try p.apply(.insertItem(vid, titles.id, inside)); try p.apply(.insertItem(vid, titles.id, outside))

        let long = ResolvedVideo(project: p, video: p.videos[0])
        // Two stretches, in this order: 6–7 s (a hook) then 0–4 s of the edited long-form.
        let short = Shorts.make(from: long, ranges: [TimeRange(6, 7), TimeRange(0, 4)], name: Shorts.nextName(in: p))
        #expect(short.spine.first.map { $0.range.start } == long.segments.first { $0.timeline.contains(6) }.map { $0.segment.range.start + 6 - $0.timeline.start })
        #expect(short.name == "Short 1" && short.kind == .short && short.canvas == .portrait)
        try p.apply(.addVideo(short))
        let r = ResolvedVideo(project: p, video: p.videos[1])
        #expect(abs(r.duration - 5) < 1e-9)
        #expect(r.wordTimes[words[1].id] == nil)                    // the long-form's cut carries over
        #expect(p.videos[1].spine[1].startsScene)                  // the second stretch is a new scene
        let titleTexts = p.videos[1].layers.flatMap(\.items).compactMap { if case .title(let t, _) = $0.content { t } else { nil } }
        #expect(titleTexts == ["In"])                               // only items over the stretches
        let bed = try #require(p.videos[1].layers.first { $0.kind == .music }?.items.first)
        #expect(r.itemTimes[bed.id] == TimeRange(0, 5))              // fixed times moved to the Short
        #expect(p.videos[0].layers.flatMap(\.items).count == 3)     // the long-form is untouched

        try p.apply(.renameVideo(short.id, "Why Czech"))
        #expect(p.videos[1].name == "Why Czech")
        try p.apply(.deleteVideo(short.id))
        #expect(throws: EditError.lastVideo) { try p.apply(.deleteVideo(vid)) }
    }
}

@Suite struct FaceTrackTests {
    @Test func smallWobblesAreIgnoredAndRealMovesFollowedSmoothly() {
        // 20 s at 4 samples a second: the face wobbles around 0.4, a few misses and one wrong
        // detection, then moves to 0.7 at 10 s.
        var raw: [Double?] = (0..<80).map { i in (i < 40 ? 0.4 : 0.7) + (i % 2 == 0 ? 0.015 : -0.015) }
        raw[10] = nil; raw[11] = nil; raw[20] = 0.95
        let track = FaceTrack.smoothed(raw, interval: 0.25)
        let early = track.xs[4..<36]
        #expect(early.max()! - early.min()! < 0.02)                  // steady while it wobbles
        #expect(abs(track.x(at: 5) - 0.4) < 0.03)
        #expect(abs(track.x(at: 18) - 0.7) < 0.03)                     // got there
        // No jump: never more than 0.05 of the width between samples.
        #expect(zip(track.xs, track.xs.dropFirst()).allSatisfy { abs($1 - $0) < 0.05 })
        #expect(abs(track.x(at: 2.125) - (track.xs[8] + track.xs[9]) / 2) < 1e-9)   // between samples
    }

    @Test func noFaceMeansTheCentre() {
        #expect(FaceTrack.smoothed([nil, nil, nil], interval: 0.25).xs == [0.5, 0.5, 0.5])
    }

    @Test func sceneCropIsSetForTheWholeScene() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6)); try p.apply(.split(vid, at: 9))
        try p.apply(.setSceneCrop(vid, p.videos[0].spine[1].id, 0.3))   // the scene 6–9 only
        #expect(p.videos[0].spine.map(\.cropX) == [nil, 0.3, nil])
        try p.apply(.setFollowFace(vid, true))
        #expect(p.videos[0].followsFace)
    }
}

@Suite struct ShortLayoutTests {
    @Test func titlesAndCaptionsMoveOutOfYouTubesWayOnAShort() throws {
        var (p, vid, words) = makeSimpleProject()
        let titles = Layer(name: "Titles", kind: .title)
        let title = Item(start: .absolute(1), end: .absolute(4), content: .title(text: "Hi", style: "Bold"),
                         transform: Transform(x: 0.07, y: 0.8, scale: 1))
        try p.apply(.addLayer(vid, titles)); try p.apply(.insertItem(vid, titles.id, title))
        try p.apply(.addCaptions(vid, from: words[0].id, through: words[5].id, Captions()))
        let short = Shorts.make(from: ResolvedVideo(project: p, video: p.videos[0]), ranges: [TimeRange(0, 8)], name: "S",
                                captionStyle: .bold)
        let items = short.layers.flatMap(\.items)
        let t = try #require(items.first { if case .title = $0.content { true } else { false } })
        #expect(t.transform.y == Shorts.titleTransform.y)
        let c = try #require(items.first { if case .captions = $0.content { true } else { false } })
        #expect(c.transform == Captions.shortsCaptionsTransform)
        if case .captions(let captions) = c.content { #expect(captions.style.name == "Bold pop") }
        // Captions added to a vertical video go to the Shorts place too.
        try p.apply(.addVideo(short))
        try p.apply(.addCaptions(short.id, from: words[2].id, through: words[3].id, Captions(translateTo: .en)))
        let added = try #require(p.videos[1].layers.flatMap(\.items).last)
        #expect(added.transform == Captions.shortsSubtitlesTransform)
    }
}

@MainActor @Suite struct TitleStyleTests {
    @Test func oldTitlesKeepTheirBuiltInLook() throws {
        let item = Item(start: .absolute(0), end: .absolute(2), content: .title(text: "Hi", style: "Clean lower · white"))
        #expect(item.titleLook == .cleanWhite)
        // A saved project from before styles could be changed still loads.
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(Item.self, from: data).titleLook == .cleanWhite)
    }

    @Test func aTitleKeepsItsOwnCopyOfTheStyle() {
        var item = Item(start: .absolute(0), end: .absolute(2), content: .title(text: "Advenie Vienet", style: "Wide bar"))
        var mine = TitleStyle(name: "Title style 1")
        mine.font = "Avenir Next"; mine.color = "#FF3B30"; mine.boxColor = nil
        item.setTitleLook(mine)
        #expect(item.titleLook == mine)
        if case .title(let text, let name) = item.content { #expect(text == "Advenie Vienet" && name == "Title style 1") }
    }

    @Test func newAnimations() {
        #expect(TextAnimation.state(at: 0, length: 4, in: .typewriter, out: nil).reveal == 0)
        #expect(TextAnimation.state(at: 0.45, length: 4, in: .typewriter, out: nil).reveal == 0.5)
        #expect(TextAnimation.state(at: 0, length: 4, in: .slideLeft, out: nil).shift < 0)
        #expect(TextAnimation.state(at: 0, length: 4, in: .zoom, out: nil).scale > 1)
        #expect(TextAnimation.state(at: 0, length: 4, in: .blur, out: nil).blur > 0)
        #expect(TextAnimation.state(at: 2, length: 4, in: .blur, out: .typewriter) == .still)
        // Going out plays it backwards: at the very end it's gone again.
        #expect(TextAnimation.state(at: 4, length: 4, in: nil, out: .typewriter).reveal == 0)
    }
}

@MainActor @Suite struct TitleStyleCodingTests {
    @Test func aShortSavedStyleFillsInTheRest() throws {
        let json = ##"{"name":"Mine","font":"Avenir Next","color":"#FF3B30"}"##
        let s = try JSONDecoder().decode(TitleStyle.self, from: Data(json.utf8))
        #expect(s.name == "Mine" && s.font == "Avenir Next" && s.size == 46 && s.boxColor == nil)
        // Round trip keeps everything.
        var full = TitleStyle.yellowTile; full.align = .center; full.outlineWidth = 3
        #expect(try JSONDecoder().decode(TitleStyle.self, from: JSONEncoder().encode(full)) == full)
    }
}

/// Zoom on a few words only (QUICK-003, the selection popup's Zoom).
@Suite struct RangeZoomTests {
    @Test func zoomsOnlyTheStretchAndJoinsBack() throws {
        var (p, vid, _) = makeSimpleProject()
        let zoom = Zoom(amount: 1.2, easeSeconds: 0.4)
        try p.apply(.setRangeZoom(vid, TimeRange(3, 6), zoom))
        let spine = p.videos[0].spine
        #expect(spine.count == 3)
        #expect(spine.map(\.zoom) == [nil, zoom, nil])
        #expect(spine.allSatisfy { !$0.startsScene || $0.id == spine[0].id })     // no new scenes
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.segments[1].timeline.start - 3) < 1e-9 && abs(r.segments[1].timeline.end - 6) < 1e-9)
        // It eases in where the words begin, not at the scene's start.
        #expect(abs(r.zoomStart(of: 1) - 3) < 1e-9)
        #expect(r.zoomStart(of: 2) == 6)
        // Taking it off joins the pieces again.
        try p.apply(.setRangeZoom(vid, TimeRange(3, 6), nil))
        #expect(p.videos[0].spine.count == 1)
    }

    @Test func aWholeSceneZoomStillEasesFromTheSceneStart() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.setSceneZoom(vid, p.videos[0].spine[0].id, Zoom(amount: 1.11, easeSeconds: 0.4)))
        try p.apply(.deleteWords(vid, from: words[4].id, through: words[4].id))      // a cut inside it
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.segments.count == 2)
        #expect(r.zoomStart(of: 1) == 0)
    }
}

extension RangeZoomTests {
    /// A pause of exactly the minimum length keeps its pill when the piece it's in is split
    /// earlier on (it came out as 0.4999999 s and disappeared). The numbers are from a real
    /// project where that happened.
    @Test func aPauseOfExactlyTheMinimumSurvivesASplit() throws {
        var p = Project(name: "Gap")
        let intro = SourceMedia(name: "intro.mp4", location: .referenced(path: "/intro.mp4", bookmark: nil),
                                kind: .clip, duration: 6, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let take = SourceMedia(name: "take.mov", location: .referenced(path: "/take.mov", bookmark: nil),
                               kind: .camera, duration: 300, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        p.sources = [intro, take]
        let words = [Word(text: "tady,", range: TimeRange(251.35, 251.81000000000003), language: .cs),
                     Word(text: "je", range: TimeRange(252.31, 253.32), language: .cs)]
        p.transcripts = [Transcript(source: take.id, words: words)]
        var whole = Video(name: "Long-form")
        whole.spine = [Segment(source: intro.id, range: TimeRange(0, 6)), Segment(source: take.id, range: TimeRange(0, 300))]
        var split = whole
        // Zoomed from 23 s to 25.32 s of the take (as the selection popup's Zoom does).
        split.spine = [whole.spine[0], Segment(source: take.id, range: TimeRange(0, 23)),
                       Segment(source: take.id, range: TimeRange(23, 25.32), zoom: Zoom(amount: 1.11, easeSeconds: 0.4)),
                       Segment(source: take.id, range: TimeRange(25.32, 300))]
        let gaps = { (v: Video) in Script.tokens(project: p, video: v).filter { if case .gap = $0 { true } else { false } }.count }
        #expect(gaps(whole) == 1)
        #expect(gaps(split) == 1)
    }
}
