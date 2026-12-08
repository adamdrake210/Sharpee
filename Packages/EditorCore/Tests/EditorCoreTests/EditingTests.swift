import Foundation
import Testing
@testable import EditorCore

// Tests use Swift Testing (`@Test`, `#expect`). Run with: cd Packages/EditorCore && swift test
// (Tests are split by area: editing, transcript, captions, scenes, audio, fragments and
// combos, recording, speed.)

/// A tiny project: one recording of ten 1-second words with 0.5 s pauses between them.
/// Word i runs from 1.5·i to 1.5·i + 1 in source time.
func makeSimpleProject() -> (Project, VideoID, [Word]) {
    var p = Project(name: "Test")
    let src = SourceMedia(name: "a.mov", location: .referenced(path: "/a.mov", bookmark: nil),
                          kind: .camera, duration: 15, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    let words = (0..<10).map { i in
        Word(text: "w\(i)", range: TimeRange(1.5 * Double(i), 1.5 * Double(i) + 1), language: .en,
             paragraphStart: i == 0)
    }
    p.sources = [src]
    p.transcripts = [Transcript(source: src.id, words: words)]
    var v = Video(name: "Long-form")
    v.spine = [Segment(source: src.id, range: TimeRange(0, 15))]
    p.videos = [v]
    return (p, v.id, words)
}

@Suite struct ResolverTests {
    @Test func wordsMapToTimelineWhenUncut() {
        let (p, _, words) = makeSimpleProject()
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 15)
        #expect(r.keptWords.count == 10)
        #expect(r.wordTimes[words[3].id] == TimeRange(4.5, 5.5))
        #expect(r.word(at: 4.9) == words[3].id)
        #expect(r.word(at: 5.6) == words[3].id)     // in the pause after w3: still w3
    }
}

@Suite struct CuttingTests {
    @Test func deletingWordsRemovesThemAndTheirTrailingPause() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.deleteWords(vid, from: words[2].id, through: words[3].id))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        // Cut from start of w2 (3.0) to start of w4 (6.0): 3 s shorter.
        #expect(r.duration == 12)
        #expect(r.wordTimes[words[2].id] == nil)
        #expect(r.wordTimes[words[3].id] == nil)
        #expect(r.wordTimes[words[4].id]?.start == 3.0)   // w4 now sits where w2 was
        #expect(p.videos[0].spine.count == 2)
    }

    @Test func restoringACutPutsTheWordsBackAndJoinsTheClip() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.deleteWords(vid, from: words[2].id, through: words[3].id))
        let tokens = Script.tokens(project: p, video: p.videos[0])
        let marker = tokens.compactMap { if case .cut(let m) = $0 { m } else { nil } }.first
        #expect(marker?.removedText == "w2 w3")
        try p.apply(.restore(vid, source: marker!.source, range: marker!.range))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 15)
        #expect(r.keptWords.count == 10)
        #expect(p.videos[0].spine.count == 1)            // the two pieces joined again
    }

    @Test func deletingTheLastWordsCutsToTheirEnd() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.deleteWords(vid, from: words[8].id, through: words[9].id))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        // From w8 start (12.0) to w9 end (14.5); the 0.5 s tail stays.
        #expect(abs(r.duration - 12.5) < 1e-9)
    }

    @Test func correctingAWordNeverCuts() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.correctWord(words[1].id, text: "Czech"))
        let r = ResolvedVideo(project: p, video: p.video(vid)!)
        #expect(r.duration == 15)
        #expect(p.word(words[1].id)?.word.text == "Czech")
        #expect(p.word(words[1].id)?.word.originalText == "w1")
        #expect(throws: EditError.emptyText) { try p.apply(.correctWord(words[1].id, text: "  ")) }
    }

    @Test func splitMakesTwoIdenticalPieces() throws {
        var (p, vid, _) = makeSimpleProject()
        p.videos[0].spine[0].zoom = Zoom()
        try p.apply(.split(vid, at: 7))
        let spine = p.videos[0].spine
        #expect(spine.count == 2)
        #expect(spine[0].range == TimeRange(0, 7))
        #expect(spine[1].range == TimeRange(7, 15))
        #expect(spine[1].zoom == Zoom())
        #expect(spine[0].id != spine[1].id)
    }
}

@Suite struct AnchorTests {
    @Test func itemsFollowTheSpeechWhenEarlierWordsAreCut() throws {
        var (p, vid, words) = makeSimpleProject()
        let layer = Layer(name: "Title", kind: .title)
        let item = Item(start: .word(words[6].id, edge: .start, offset: 0),
                        end: .word(words[7].id, edge: .end, offset: 0),
                        content: .title(text: "Hi", style: "Bold"))
        try p.apply(.addLayer(vid, layer))
        try p.apply(.insertItem(vid, layer.id, item))
        #expect(ResolvedVideo(project: p, video: p.videos[0]).itemTimes[item.id] == TimeRange(9, 11.5))

        try p.apply(.deleteWords(vid, from: words[1].id, through: words[2].id))   // 3 s earlier
        #expect(ResolvedVideo(project: p, video: p.videos[0]).itemTimes[item.id] == TimeRange(6, 8.5))
    }

    @Test func anchorOnACutWordMovesToTheNextWord() throws {
        var (p, vid, words) = makeSimpleProject()
        let layer = Layer(name: "Title", kind: .title)
        let item = Item(start: .word(words[4].id, edge: .start, offset: 0),
                        end: .word(words[6].id, edge: .end, offset: 0),
                        content: .title(text: "Hi", style: "Bold"))
        try p.apply(.addLayer(vid, layer))
        try p.apply(.insertItem(vid, layer.id, item))
        try p.apply(.deleteWords(vid, from: words[4].id, through: words[4].id))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.itemTimes[item.id]?.start == r.wordTimes[words[5].id]?.start)
    }

    @Test func absoluteAnchorsStayPut() throws {
        var (p, vid, words) = makeSimpleProject()
        let layer = Layer(name: "Music", kind: .music,
                          items: [Item(start: .absolute(0), end: .absolute(5), content: .sound(name: "intro"))])
        try p.apply(.addLayer(vid, layer))
        try p.apply(.deleteWords(vid, from: words[0].id, through: words[1].id))
        #expect(ResolvedVideo(project: p, video: p.videos[0]).itemTimes[layer.items[0].id] == TimeRange(0, 5))
    }
}

@Suite struct LayerOrderTests {
    @Test func moveLayerForwardAndBack() throws {
        var (p, vid, _) = makeSimpleProject()
        let a = Layer(name: "A", kind: .image), b = Layer(name: "B", kind: .title), c = Layer(name: "C", kind: .caption)
        for l in [a, b, c] { try p.apply(.addLayer(vid, l)) }
        try p.apply(.moveLayer(vid, a.id, .forward))
        #expect(p.videos[0].layers.map(\.name) == ["B", "A", "C"])
        try p.apply(.moveLayer(vid, c.id, .toBack))
        #expect(p.videos[0].layers.map(\.name) == ["C", "B", "A"])
        try p.apply(.moveLayer(vid, c.id, .backward))      // already at the back: no change
        #expect(p.videos[0].layers.map(\.name) == ["C", "B", "A"])
    }

    /// Sound and music layers aren't drawn, so one step forward or back skips them: the
    /// picture always changes.
    @Test func moveLayerStepsPastSoundLayers() throws {
        var (p, vid, _) = makeSimpleProject()
        let image = Layer(name: "Image", kind: .image), music = Layer(name: "Music", kind: .music)
        let captions = Layer(name: "Captions", kind: .caption)
        for l in [image, music, captions] { try p.apply(.addLayer(vid, l)) }
        try p.apply(.moveLayer(vid, image.id, .forward))
        #expect(p.videos[0].layers.map(\.name) == ["Music", "Captions", "Image"])
        try p.apply(.moveLayer(vid, image.id, .backward))
        #expect(p.videos[0].layers.map(\.name) == ["Music", "Image", "Captions"])
        try p.apply(.moveLayer(vid, captions.id, .backward))
        #expect(p.videos[0].layers.map(\.name) == ["Music", "Captions", "Image"])
        try p.apply(.moveLayer(vid, captions.id, .backward))   // nothing visual behind it: no change
        #expect(p.videos[0].layers.map(\.name) == ["Music", "Captions", "Image"])
        try p.apply(.moveLayer(vid, music.id, .forward))       // a sound layer still moves one step
        #expect(p.videos[0].layers.map(\.name) == ["Captions", "Music", "Image"])
    }

    /// Text is "under a picture" only when an image or video further forward shows at the
    /// same time.
    @Test func textUnderPictures() throws {
        var (p, vid, _) = makeSimpleProject()
        let title = Item(start: .absolute(0), end: .absolute(4), content: .title(text: "Hi", style: "default"))
        let later = Item(start: .absolute(8), end: .absolute(9), content: .title(text: "Later", style: "default"))
        let picture = Item(start: .absolute(2), end: .absolute(6), content: .image(name: "logo"))
        let titles = Layer(name: "Titles", kind: .title, items: [title, later])
        let images = Layer(name: "Images", kind: .image, items: [picture])
        try p.apply(.addLayer(vid, titles))
        try p.apply(.addLayer(vid, images))
        #expect(ResolvedVideo(project: p, video: p.videos[0]).textUnderPictures == [title.id])
        try p.apply(.moveLayer(vid, titles.id, .forward))
        #expect(ResolvedVideo(project: p, video: p.videos[0]).textUnderPictures.isEmpty)
    }

    /// Deleting a layer takes its items with it, and nothing keeps pointing at it.
    @Test func deleteLayerClearsWhatPointedAtIt() throws {
        var (p, vid, words) = makeSimpleProject()
        let voice = Layer(name: "Voiceover", kind: .sound)
        var captions = Captions()
        captions.layer = voice.id
        let cap = Item(start: .word(words[0].id, edge: .start, offset: 0), end: .word(words[2].id, edge: .end, offset: 0),
                       content: .captions(captions))
        let captionLayer = Layer(name: "Captions", kind: .caption, items: [cap])
        try p.apply(.addLayer(vid, voice))
        try p.apply(.addLayer(vid, captionLayer))
        try p.apply(.setTranscriptLayer(vid, voice.id))

        try p.apply(.deleteLayer(vid, voice.id))
        let v = p.videos[0]
        #expect(v.layers.map(\.name) == ["Captions"])
        #expect(v.transcriptLayer == nil)
        guard case .captions(let c) = v.layers[0].items[0].content else { Issue.record("not captions"); return }
        #expect(c.layer == nil)        // back to the scenes' words
        #expect(throws: EditError.self) { try p.apply(.deleteLayer(vid, voice.id)) }
    }

    @Test func renameLayer() throws {
        var (p, vid, _) = makeSimpleProject()
        let layer = Layer(name: "Computer sound", kind: .sound)
        try p.apply(.addLayer(vid, layer))
        try p.apply(.renameLayer(vid, layer.id, "Game audio"))
        #expect(p.videos[0].layer(layer.id)?.name == "Game audio")
        #expect(throws: EditError.self) { try p.apply(.renameLayer(vid, LayerID(), "x")) }
    }
}

@MainActor @Suite struct EditorTests {
    @Test func undoRedoAndFailedTransactions() throws {
        let (p, vid, words) = makeSimpleProject()
        let editor = Editor(project: p)
        try editor.apply(.deleteWords(vid, from: words[0].id, through: words[0].id), label: "Cut")
        try editor.apply(.correctWord(words[5].id, text: "five"), label: "Correct")
        #expect(editor.history.map(\.label) == ["Cut", "Correct"])

        // A transaction with one bad operation changes nothing.
        let before = ResolvedVideo(project: editor.project, video: editor.project.videos[0]).duration
        #expect(throws: EditError.self) {
            try editor.apply([.deleteWords(vid, from: words[1].id, through: words[1].id),
                              .correctWord(WordID(), text: "x")], label: "Bad")
        }
        #expect(ResolvedVideo(project: editor.project, video: editor.project.videos[0]).duration == before)
        #expect(editor.history.count == 2)

        editor.undo()
        #expect(editor.project.word(words[5].id)?.word.text == "w5")
        editor.redo()
        #expect(editor.project.word(words[5].id)?.word.text == "five")

        editor.revert(to: editor.history[0].id)
        #expect(editor.history.isEmpty)
        #expect(ResolvedVideo(project: editor.project, video: editor.project.videos[0]).duration == 15)
    }
}

@Suite struct ScriptTests {
    @Test func gapsCutsAndDividers() throws {
        let (p, _) = SampleProject.make()
        let tokens = Script.tokens(project: p, video: p.videos[0], transcribing: [:])
        let cuts = tokens.filter { if case .cut = $0 { true } else { false } }
        let gaps = tokens.compactMap { if case .gap(_, let d) = $0 { d } else { nil } }
        let dividers = tokens.filter { if case .recordingDivider = $0 { true } else { false } }
        let transcribing = tokens.filter { if case .transcribing = $0 { true } else { false } }
        #expect(cuts.count == 4)
        #expect(gaps.contains { abs($0 - 1.2) < 0.01 })
        #expect(dividers.count == 2)
        #expect(transcribing.count == 1)
        #expect(tokens.contains(.languageSwitch(.en)))
        // Zoom splits must not show up as cuts.
        #expect(p.videos[0].spine.contains { $0.zoom != nil })
    }

    @Test func timecodeFormatting() {
        #expect(Timecode.string(134.08) == "02:14.08")
        #expect(Timecode.string(133.4, decimals: 1) == "02:13.4")
        #expect(Timecode.string(3725, decimals: 0) == "1:02:05")
    }
}

@Suite struct PersistenceTests {
    @Test func saveAndLoadRoundTrip() throws {
        let (p, _) = SampleProject.make()
        let dir = FileManager.default.temporaryDirectory.appending(path: "test-\(UUID()).vedproj")
        defer { try? FileManager.default.removeItem(at: dir) }
        try ProjectStore.save(p, to: dir)
        let loaded = try ProjectStore.load(from: dir)
        #expect(loaded.name == p.name)
        #expect(loaded.videos[0].spine == p.videos[0].spine)
        #expect(loaded.transcripts[0].words == p.transcripts[0].words)

        let tx = Transaction(label: "Cut", origin: .agent(name: "Claude Code"), ops: [.split(p.videos[0].id, at: 3)], timestamp: Date())
        try ProjectStore.appendToLog(tx, in: dir)
        try ProjectStore.appendToLog(tx, in: dir)
        let log = try String(contentsOf: dir.appending(path: "log/operations.jsonl"), encoding: .utf8)
        #expect(log.split(separator: "\n").count == 2)
    }
}

@Suite struct TimelineEditTests {
    @Test func deletingARangeCutsAnyStretch() throws {
        var (p, vid, words) = makeSimpleProject()
        try p.apply(.deleteRange(vid, TimeRange(1.0, 1.5)))      // the pause after w0, no words
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - 14.5) < 1e-9 && r.keptWords.count == 10)
        try p.apply(.deleteRange(vid, TimeRange(0, 2.0)))        // w0, w1 (its midpoint is cut)
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.wordTimes[words[0].id] == nil && r.wordTimes[words[2].id] != nil)
        #expect(throws: EditError.self) { try p.apply(.deleteRange(vid, TimeRange(50, 60))) }
    }

    @Test func trimmingAClipKeepsItInTheRecording() throws {
        var (p, vid, _) = makeSimpleProject()
        let seg = p.videos[0].spine[0].id
        try p.apply(.trimSegment(vid, seg, TimeRange(2, 9)))
        #expect(p.videos[0].spine[0].range == TimeRange(2, 9))
        try p.apply(.trimSegment(vid, seg, TimeRange(-5, 99)))   // clamped to the recording
        #expect(p.videos[0].spine[0].range == TimeRange(0, 15))
    }
}

@Suite struct ClipTests {
    @Test func aTeaserOfCopiedMomentsLeavesTheWordsWithTheOriginal() throws {
        var (p, vid, words) = makeSimpleProject()
        // Two moments, 6–8 s (word 4) and 12–14.5 s (word 8), copied to the start.
        let ops = Clips.insertOperations([TimeRange(6, 7), TimeRange(12, 13)], at: 0, video: vid, project: p)
        #expect(ops.count == 2)
        for op in ops { try p.apply(op) }
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - 17) < 1e-9)
        #expect(r.keptWords == words.map(\.id))                         // each word once, in order
        #expect(r.wordTimes[words[4].id] == TimeRange(8, 9))           // the original, 2 s later
        #expect(r.word(at: 0.5) == nil)                                 // the teaser has no words of its own
        #expect(p.videos[0].spine.prefix(2).allSatisfy { $0.isRepeat == true && $0.startsScene || $0.isRepeat == true })
        #expect(p.videos[0].spine[1].startsScene && p.videos[0].spine[2].startsScene)
        let shown = Script.tokens(project: p, video: p.videos[0]).compactMap { if case .word(let id, _, _) = $0 { id } else { nil } }
        #expect(shown == words.map(\.id))                               // the transcript lists each word once
        let cuts = Script.tokens(project: p, video: p.videos[0]).filter { if case .cut = $0 { true } else { false } }
        #expect(cuts.isEmpty)                                          // jumping between copies isn't a cut
        // Cut the original word 4: the teaser copy takes it over.
        try p.apply(.deleteWords(vid, from: words[4].id, through: words[4].id))
        let after = ResolvedVideo(project: p, video: p.videos[0])
        #expect(after.wordTimes[words[4].id].map { $0.start < 1 } == true)
    }
}

@Suite struct TightenGapTests {
    @Test func everyGapBetweenWordsIsCutDownSoundsAndAll() throws {
        var (p, vid, words) = makeSimpleProject()     // ten 1 s words, 0.5 s between (no pause data)
        try p.apply(.tightenGaps(vid, longerThan: 0.15, to: 0.1))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - (10 + 9 * 0.1 + 0.5)) < 1e-6)      // the 0.5 s after the last word isn't between words
        let gaps = zip(words, words.dropFirst()).map { r.wordTimes[$1.id]!.start - r.wordTimes[$0.id]!.end }
        #expect(gaps.allSatisfy { abs($0 - 0.1) < 1e-6 })
        #expect(r.keptWords.count == 10)                              // no word lost
        try p.apply(.tightenGaps(vid, longerThan: 0.15, to: 0.1))     // nothing left: no change, no error
        #expect(abs(ResolvedVideo(project: p, video: p.videos[0]).duration - 11.4) < 1e-6)
    }
}

@MainActor @Suite struct VideoShapeTests {
    private func clip(width: Int, height: Int) -> SourceMedia {
        SourceMedia(name: "clip.mov", location: .referenced(path: "/clip.mov", bookmark: nil), kind: .camera,
                    duration: 10, fps: 30, pixelWidth: width, pixelHeight: height)
    }

    @Test func portraitFootageMakesAnEmptyVideoVertical() throws {
        let editor = Editor(project: Project.empty(name: "Phone"))
        let id = editor.project.videos[0].id
        try editor.apply(.appendMedia(id, clip(width: 1080, height: 1920)), label: "Add")
        #expect(editor.project.video(id)!.canvas == .portrait && editor.project.video(id)!.kind == .short)
        // A second clip doesn't change it, whatever its shape.
        try editor.apply(.appendMedia(id, clip(width: 1920, height: 1080)), label: "Add")
        #expect(editor.project.video(id)!.canvas == .portrait)
        // Switched back by hand (one undo step).
        try editor.apply(.setVertical(id, false), label: "Landscape")
        #expect(editor.project.video(id)!.canvas == .landscape && editor.project.video(id)!.kind == .longForm)
        editor.undo()
        #expect(editor.project.video(id)!.canvas == .portrait)
    }

    @Test func landscapeFootageLeavesTheVideoAlone() throws {
        let editor = Editor(project: Project.empty(name: "Talk"))
        let id = editor.project.videos[0].id
        try editor.apply(.appendMedia(id, clip(width: 1920, height: 1080)), label: "Add")
        #expect(editor.project.video(id)!.canvas == .landscape && editor.project.video(id)!.kind == .longForm)
        // Portrait footage added later doesn't flip a video that already has footage.
        try editor.apply(.appendMedia(id, clip(width: 1080, height: 1920)), label: "Add")
        #expect(editor.project.video(id)!.canvas == .landscape)
    }
}

@MainActor @Suite struct ItemSplitTests {
    @Test func splittingAVoiceoverKeepsHowItPlaysAndLeavesTheScenes() throws {
        var (p, vid, _) = makeSimpleProject()
        let voice = SourceMedia(name: "Take 1 voice", location: .recorded(relativePath: "recordings/Take 1 voice.m4a"),
                                kind: .audio, duration: 3, fps: 30, pixelWidth: 0, pixelHeight: 0)
        for op in Recordings.voiceoverOperations(voice, at: 2, footageVolume: nil, video: vid, project: p) { try p.apply(op) }
        var layer = try #require(p.videos[0].layers.first)
        var item = layer.items[0]
        item.fadeIn = 0.2; item.fadeOut = 0.3
        try p.apply(.updateItem(vid, item))
        let spine = p.videos[0].spine
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.split(item, at: 2.02) == nil)                    // too close to the start
        let (a, b) = try #require(r.split(item, at: 3.5))
        try p.apply(.updateItem(vid, a)); try p.apply(.insertItem(vid, layer.id, b))
        let after = ResolvedVideo(project: p, video: p.videos[0])
        let ta = try #require(after.itemTimes[a.id]), tb = try #require(after.itemTimes[b.id])
        #expect(abs(ta.start - 2) < 1e-6 && abs(ta.end - 3.5) < 1e-6)
        #expect(abs(tb.start - 3.5) < 1e-6 && abs(tb.end - 5) < 1e-6)
        #expect(abs((b.mediaOffset ?? 0) - 1.5) < 1e-6 && a.mediaOffset == nil)
        #expect(a.fadeIn == 0.2 && a.fadeOut == nil && b.fadeIn == nil && b.fadeOut == 0.3)
        #expect(p.videos[0].spine == spine)                        // the scenes are untouched
        // Deleting the second half leaves the first, and the scenes, where they were.
        try p.apply(.deleteItems(vid, [b.id]))
        layer = try #require(p.videos[0].layers.first)
        #expect(layer.items.map(\.id) == [a.id] && p.videos[0].spine == spine)
    }
}

@MainActor @Suite struct VideoCopyTests {
    /// A copy plays the same, with its own IDs; a voiceover is noticed (and its transcript kept).
    @Test func duplicatingKeepsTheEditWithNewIdsAndSeesTheVoiceover() throws {
        var (p, vid, _) = makeSimpleProject()
        #expect(!p.videos[0].hasVoiceover(in: p))
        try p.apply(.deleteRange(vid, TimeRange(3, 6)))
        let voice = SourceMedia(name: "Take 1 voice", location: .recorded(relativePath: "recordings/Take 1 voice.m4a"),
                                kind: .audio, duration: 3, fps: 30, pixelWidth: 0, pixelHeight: 0)
        for op in Recordings.voiceoverOperations(voice, at: 2, footageVolume: 0, video: vid, project: p) { try p.apply(op) }
        let layer = try #require(p.videos[0].layers.first).id
        try p.apply(.setTranscriptLayer(vid, layer))
        let original = p.videos[0]
        #expect(original.hasVoiceover(in: p))
        let copy = original.duplicated(name: "Copy")
        try p.apply(.addVideo(copy))
        #expect(copy.id != original.id && copy.name == "Copy")
        #expect(Set(copy.spine.map(\.id)).isDisjoint(with: original.spine.map(\.id)))
        #expect(copy.layers[0].id != layer && copy.transcriptLayer == copy.layers[0].id)
        #expect(copy.layers[0].items[0].id != original.layers[0].items[0].id)
        let a = ResolvedVideo(project: p, video: original), b = ResolvedVideo(project: p, video: copy)
        #expect(a.duration == b.duration && Array(a.itemTimes.values) .sorted { $0.start < $1.start } == Array(b.itemTimes.values).sorted { $0.start < $1.start })
        #expect(copy.hasVoiceover(in: p))
        // A Short of it keeps the voiceover transcript.
        let short = Shorts.make(from: a, ranges: [TimeRange(0, 8)], name: "S")
        #expect(short.transcriptLayer != nil && short.transcriptLayer == short.layers.first?.id)
    }
}

@MainActor @Suite struct MarkerTests {
    /// A marker stays at its words when earlier parts are cut, is saved with the video, and
    /// a project saved before markers existed still opens.
    @Test func markersFollowCutsAndAreSaved() throws {
        var (p, vid, words) = makeSimpleProject()
        let r0 = ResolvedVideo(project: p, video: p.videos[0])
        let marker = Marker(at: r0.anchor(at: 9.2), note: "title: Why Czech is hard")   // in w6 (9.0–10.0)
        try p.apply(.addMarker(vid, marker))
        try p.apply(.deleteRange(vid, TimeRange(1.5, 4.5)))                              // w1 and w2 go
        let placed = ResolvedVideo(project: p, video: p.videos[0]).placedMarkers
        #expect(placed.count == 1 && abs(placed[0].time - 6.2) < 1e-6)
        #expect(ResolvedVideo(project: p, video: p.videos[0]).word(at: placed[0].time) == words[6].id)

        var done = marker
        done.status = .failed; done.reply = "No combo called boom."
        try p.apply(.updateMarker(vid, done))
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        #expect(back.videos[0].markers == [done])

        // Older files have no "markerList" key.
        var plain = p
        try plain.apply(.deleteMarkers(vid, [marker.id]))
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!json.contains("markerList"))
        #expect(try JSONDecoder().decode(Project.self, from: Data(json.utf8)).videos[0].markers.isEmpty)

        // A copy of the video has its own markers.
        let copy = p.videos[0].duplicated(name: "Copy")
        #expect(copy.markers.count == 1 && copy.markers[0].id != marker.id && copy.markers[0].note == marker.note)
    }
}

@Suite struct AnchorHelperTests {
    @Test func shiftingKeepsTheKind() {
        let id = WordID()
        #expect(Anchor.word(id, edge: .end, offset: 0.2).shifted(by: 3) == .word(id, edge: .end, offset: 3.2))
        #expect(Anchor.absolute(10).shifted(by: 2.5) == .absolute(12.5))
        #expect(Anchor.absolute(1).isAbsolute)
        #expect(!Anchor.word(id, edge: .start, offset: 0).isAbsolute)
    }

    @Test func anAnchorLikeAnotherOne() {
        let (p, _, words) = makeSimpleProject()
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.anchor(at: 4.6, keepingKindOf: .absolute(0)) == .absolute(4.6))
        guard case .word(let id, _, let offset) = r.anchor(at: 4.6, keepingKindOf: .word(words[0].id, edge: .start, offset: 0))
        else { Issue.record("not a word anchor"); return }
        #expect(id == words[3].id)                  // w3 plays from 4.5 s
        #expect(abs(offset - 0.1) < 0.0001)
    }

    /// Splitting a scene in two: the transition into it stays with the first half (which
    /// starts the scene); the second half starts a new scene with no transition of its own.
    @Test func splittingKeepsTheTransitionOnTheFirstHalf() throws {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        let fade = Transition(kind: .crossfade, duration: 0.5)
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, fade))
        try p.apply(.split(vid, at: 9))
        let spine = p.videos[0].spine
        #expect(spine.count == 3)
        #expect(spine[1].transition == fade && spine[1].startsScene)
        #expect(spine[2].transition == nil && spine[2].startsScene)
    }
}
