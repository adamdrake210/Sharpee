import Foundation
import Testing
@testable import EditorCore

// Tests use Swift Testing (`@Test`, `#expect`). Run with: cd Packages/EditorCore && swift test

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

@MainActor
@Suite struct ImportTests {
    func media(_ name: String, _ duration: Double) -> SourceMedia {
        SourceMedia(name: name, location: .referenced(path: "/tmp/\(name)", bookmark: nil), kind: .camera,
                    duration: duration, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
    }

    @Test func appendingMediaPlacesTheWholeFileAtTheEnd() throws {
        let editor = Editor(project: .empty(name: "Test"))
        let video = editor.project.videos[0].id
        let a = media("a.mov", 10), b = media("b.mov", 4)
        try editor.apply(.appendMedia(video, a), label: "Import")
        try editor.apply(.appendMedia(video, b), label: "Import")
        let resolved = ResolvedVideo(project: editor.project, video: editor.project.videos[0])
        #expect(editor.project.sources.map(\.name) == ["a.mov", "b.mov"])
        #expect(resolved.duration == 14)
        #expect(resolved.segments[1].timeline == TimeRange(10, 14))
        // No transcript yet: the script shows a placeholder per recording.
        let tokens = Script.tokens(project: editor.project, video: editor.project.videos[0])
        #expect(tokens.filter { if case .transcribing = $0 { true } else { false } }.count == 2)

        // Undo removes it from the scene and the project.
        editor.undo()
        #expect(editor.project.sources.count == 1)
        #expect(editor.project.videos[0].spine.count == 1)
    }

    @Test func emptyMediaIsRefused() {
        let editor = Editor(project: .empty(name: "Test"))
        #expect(throws: EditError.emptyMedia) {
            try editor.apply(.appendMedia(editor.project.videos[0].id, media("x.mov", 0)), label: "Import")
        }
    }
}

@MainActor
@Suite struct TranscriptionTests {
    @Test func chunksBecomeWordsWithSentencesParagraphsAndLanguages() {
        let chunks = [
            RecognizedChunk(offset: 0, languageCode: "en", words: [
                .init(text: " So", start: 0.0, end: 0.2), .init(text: " today", start: 0.25, end: 0.6),
                .init(text: " Czech", start: 0.7, end: 1.0), .init(text: ".", start: 1.0, end: 1.0),
                .init(text: "[BLANK_AUDIO]", start: 1.0, end: 3.0),
            ]),
            // Starts 2 s after the last English word: a pause after a sentence → new paragraph.
            RecognizedChunk(offset: 3.0, languageCode: "cs", words: [
                .init(text: " Dobrý", start: 0.0, end: 0.3), .init(text: " den!", start: 0.35, end: 0.7),
            ]),
        ]
        let words = TranscriptAssembly.words(from: chunks)
        #expect(words.map(\.text) == ["So", "today", "Czech.", "Dobrý", "den!"])
        #expect(words.map(\.language) == [.en, .en, .en, .cs, .cs])
        #expect(words[2].sentenceEnd && words[4].sentenceEnd && !words[1].sentenceEnd)
        #expect(words.map(\.paragraphStart) == [true, false, false, true, false])
        #expect(words[3].range == TimeRange(3.0, 3.3))
    }

    @Test func analysisSurvivesUndo() throws {
        let editor = Editor(project: .empty(name: "T"))
        let media = SourceMedia(name: "a.mov", location: .referenced(path: "/a", bookmark: nil), kind: .camera,
                                duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        try editor.apply(.appendMedia(editor.project.videos[0].id, media), label: "Import")
        try editor.apply(.split(editor.project.videos[0].id, at: 2), label: "Split")
        editor.addAnalysis { $0.setTranscript(Transcript(source: media.id, words: [
            Word(text: "Hi", range: TimeRange(0.5, 0.8), language: .en)])) }
        editor.undo()   // undo the split: the transcript must stay
        #expect(editor.project.transcript(for: media.id)?.words.count == 1)
        editor.redo()
        #expect(editor.project.transcript(for: media.id)?.words.count == 1)
        #expect(editor.history.map(\.label) == ["Import", "Split"])
    }
}

@Suite struct RetranscribeTests {
    @Test func sentencesGetTheirOwnLanguageAndUnsureOnesKeepThePrevious() {
        func w(_ t: String, end: Bool = false) -> Word {
            var x = Word(text: t, range: TimeRange(0, 0), language: .en); x.sentenceEnd = end; return x
        }
        var words = [w("Ahoj,"), w("jak"), w("se"), w("máš?", end: true), w("OK.", end: true),
                     w("I'm"), w("fine.", end: true)]
        TranscriptAssembly.tagLanguages(&words) { text in
            text.contains("máš") ? .cs : text.contains("fine") ? .en : nil
        }
        #expect(words.map(\.language) == [.cs, .cs, .cs, .cs, .cs, .en, .en])
    }

    @Test func transcribingAgainKeepsAnchorsAndCorrections() throws {
        var (p, vid, words) = makeSimpleProject()
        p.transcripts[0].words[3].text = "fixed"          // a correction of "w3"
        let layer = Layer(name: "Title", kind: .title)
        let item = Item(start: .word(words[6].id, edge: .start, offset: 0.1),
                        end: .word(words[7].id, edge: .end, offset: 0),
                        content: .title(text: "Hi", style: "Bold"))
        try p.apply(.addLayer(vid, layer))
        try p.apply(.insertItem(vid, layer.id, item))
        let marker = Marker(at: .word(words[5].id, edge: .start, offset: 0.2), note: "title here")
        try p.apply(.addMarker(vid, marker))
        let before = ResolvedVideo(project: p, video: p.videos[0]).itemTimes[item.id]
        let markerBefore = ResolvedVideo(project: p, video: p.videos[0]).placedMarkers[0].time

        // The new transcript hears the same words with slightly different times and new IDs.
        let again = words.map { Word(text: $0.originalText, range: TimeRange($0.range.start + 0.05, $0.range.end),
                                     language: .cs) }
        p.setTranscript(Transcript(source: p.sources[0].id, words: again))

        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.itemTimes[item.id] == before)                       // same times
        #expect(abs(r.placedMarkers[0].time - markerBefore) < 1e-9)   // the marker stays put too
        guard case .word(let id, _, let offset)? = p.videos[0].item(item.id)?.item.start else {
            Issue.record("start anchor should still be a word"); return
        }
        #expect(id == again[6].id && abs(offset - 0.05) < 1e-9)
        #expect(p.transcripts[0].words[3].text == "fixed")
        #expect(p.transcripts[0].words.count == 10)
    }
}

@Suite struct WordTimingTests {
    /// 10 s of levels at 10 ms: speech (-20 dB) except the given quiet stretches (-60 dB).
    func levels(quiet: [ClosedRange<Double>]) -> AudioChunker.Levels {
        var db = [Float](repeating: -20, count: 1000)
        for q in quiet { for i in Int(q.lowerBound * 100)..<Int(q.upperBound * 100) { db[i] = -60 } }
        return .init(db: db, frameSeconds: 0.01)
    }

    @Test func findsPausesButNotShortStops() {
        let l = levels(quiet: [2.0...3.0, 5.0...5.1, 7.0...7.4])
        let p = WordTiming.pauses(l)
        #expect(p.count == 2)                       // the 0.1 s stop isn't a pause
        #expect(abs(p[0].start - 2.0) < 0.011 && abs(p[0].end - 3.0) < 0.011)
    }

    @Test func wordEdgesFollowThePauses() {
        // whisper stretched "A" over the pause, and "B"'s onset is a little late.
        let chunk = RecognizedChunk(offset: 0, languageCode: "cs", words: [
            .init(text: "A.", start: 1.0, end: 2.9, onset: 1.0),
            .init(text: "B", start: 2.9, end: 3.5, onset: 3.15),
            .init(text: "C", start: 3.5, end: 4.0, onset: 3.6),
        ])
        let words = TranscriptAssembly.words(from: [chunk], levels: levels(quiet: [2.0...3.0]))
        #expect(abs(words[0].range.end - 2.05) < 0.011)       // ends where the quiet starts, + pad
        #expect(abs(words[1].range.start - 2.95) < 0.011)     // starts where the sound returns, - pad
        #expect(words[1].range.end == words[2].range.start)   // no pause: words touch
        #expect(!words[1].paragraphStart)                     // 0.9 s pause < 1.2 s
    }

    @Test func aWordCantStartInsideAPause() {
        let chunk = RecognizedChunk(offset: 0, languageCode: "cs", words: [
            .init(text: "A", start: 1.0, end: 1.5, onset: 1.0),
            .init(text: "B", start: 2.2, end: 3.5, onset: 2.2),   // onset inside the 2–3 s pause
        ])
        let words = TranscriptAssembly.words(from: [chunk], levels: levels(quiet: [2.0...3.0]))
        #expect(abs(words[1].range.start - 2.95) < 0.011)
        #expect(abs(words[0].range.end - 2.05) < 0.011)
    }

    @Test func boundaryInContinuousSpeechGoesToTheQuietestMoment() {
        var l = levels(quiet: [])
        l.db[395] = -35                                  // a dip at 3.95 s, near B's onset (4.0)
        let chunk = RecognizedChunk(offset: 0, languageCode: "cs", words: [
            .init(text: "A", start: 3.0, end: 4.0, onset: 3.0),
            .init(text: "B", start: 4.0, end: 5.0, onset: 4.0),
            .init(text: "C", start: 5.0, end: 6.0, onset: 5.0),
        ])
        let words = TranscriptAssembly.words(from: [chunk], levels: l)
        #expect(abs(words[1].range.start - 3.95) < 0.001 && words[0].range.end == words[1].range.start)
    }
}

@Suite struct PauseTests {
    /// The simple project, with the audio quiet in every 0.5 s gap between words, except
    /// between w2 and w3, where only the first 0.2 s is quiet (an untranscribed sound follows).
    func project() -> (Project, VideoID, [Word]) {
        var (p, vid, words) = makeSimpleProject()
        var pauses: [TimeRange] = []
        for i in 0..<9 {
            let start = 1.5 * Double(i) + 1
            pauses.append(i == 2 ? TimeRange(4.0, 4.2) : TimeRange(start, start + 0.5))
        }
        p.transcripts[0].pauses = pauses
        return (p, vid, words)
    }

    @Test func findsQuietTimeBetweenWordsOnly() {
        let (p, _, words) = project()
        let pauses = Pauses.find(project: p, video: p.videos[0])
        #expect(pauses.count == 9)
        #expect(abs(pauses[0].time.duration - 0.4) < 1e-9)       // 0.5 s minus 0.05 s pad each side
        #expect(abs(pauses[0].length - 0.5) < 1e-9)              // as heard
        #expect(pauses[0].afterWord == words[0].id)
        #expect(abs(pauses[2].time.duration - 0.1) < 1e-9)       // only the quiet part
    }

    @Test func shortenAllRemovesTheMiddleAndNeverTheSound() throws {
        var (p, vid, words) = project()
        try p.apply(.shortenPauses(vid, longerThan: 0.3, to: 0.3))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        // 8 pauses (0.5 s as heard) lost 0.2 s each; the one with a sound in it (0.2 s of
        // quiet as heard) is untouched.
        #expect(abs(r.duration - (15 - 8 * 0.2)) < 1e-9)
        #expect(r.keptWords.count == 10)
        // Every word keeps its full length.
        for w in words { #expect(abs(r.wordTimes[w.id]!.duration - 1) < 1e-9) }
        // The gap after w0 is now 0.3 s.
        #expect(abs(r.wordTimes[words[1].id]!.start - r.wordTimes[words[0].id]!.end - 0.3) < 1e-9)
        // Nothing to shorten any more.
        #expect(throws: EditError.self) { try p.apply(.shortenPauses(vid, longerThan: 0.3, to: 0.3)) }
    }

    @Test func shortenOneGap() throws {
        var (p, vid, words) = project()
        try p.apply(.shortenPausesAfter(vid, words[0].id, to: 0))
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(abs(r.duration - (15 - 0.4)) < 1e-9)
        #expect(abs(r.wordTimes[words[1].id]!.start - r.wordTimes[words[0].id]!.end - 0.1) < 1e-9)
        // Cutting words still works afterwards.
        try p.apply(.deleteWords(vid, from: words[3].id, through: words[3].id))
        #expect(ResolvedVideo(project: p, video: p.videos[0]).keptWords.count == 9)
    }

    @Test func oldTranscriptsWithoutPausesStillLoad() throws {
        let json = #"{"source":"\#(UUID().uuidString)","words":[]}"#
        let t = try JSONDecoder().decode(Transcript.self, from: Data(json.utf8))
        #expect(t.pauses.isEmpty)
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

@Suite struct SubtitleTests {
    @Test func cuesFollowPausesSentencesAndCuts() throws {
        var (p, vid, words) = makeSimpleProject()     // 10 words, 0.5 s pauses (< 0.6 s break)
        p.transcripts[0].words[2].sentenceEnd = true
        p.transcripts[0].words[1].text = "W1"         // a correction is used
        try p.apply(.deleteWords(vid, from: words[5].id, through: words[5].id))
        let cues = Subtitles.cues(project: p, video: p.videos[0])
        #expect(cues[0].text == "w0 W1 w2")           // ends at the sentence end
        #expect(cues[0].time == TimeRange(0, 4))
        #expect(!cues.contains { $0.text.contains("w5") })
        // 6 s cap: w3 starts at 4.5; w3…w8 would last longer, so a cue breaks before.
        #expect(cues.allSatisfy { $0.time.duration <= Subtitles.maxDuration })
        let srt = Subtitles.srt(cues)
        #expect(srt.hasPrefix("1\n00:00:00,000 --> 00:00:04,000\nw0 W1 w2\n"))
    }
}

@Suite struct ChunkerTests {
    @Test func cutsAtPausesAndSkipsSilence() {
        // 70 s at 10 ms frames: speech everywhere except pauses at 22 s and 47 s,
        // and silence from 60 s on.
        var db = [Float](repeating: -20, count: 7000)
        for i in 2190..<2210 { db[i] = -60 }
        for i in 4690..<4710 { db[i] = -60 }
        for i in 6000..<7000 { db[i] = -70 }
        let chunks = AudioChunker.chunks(.init(db: db, frameSeconds: 0.01))
        #expect(chunks.count == 3)
        #expect(abs(chunks[0].end - 22.0) < 0.1)
        #expect(abs(chunks[1].end - 47.0) < 0.1)
        #expect(chunks.allSatisfy { $0.duration <= AudioChunker.maxChunk + 0.01 })
        // The silent tail (60–70 s) is in the last chunk only if it holds speech; here the last
        // chunk is 47–70 s and holds speech up to 60 s, so it's kept.
        #expect(chunks.last!.end == 70)
    }
}

@Suite struct CaptionTests {
    /// Captions over w2…w6, with a sentence end after w4.
    func captioned() throws -> (Project, VideoID, [Word], Item) {
        var (p, vid, words) = makeSimpleProject()
        p.transcripts[0].words[4].sentenceEnd = true
        try p.apply(.addCaptions(vid, from: words[2].id, through: words[6].id, Captions()))
        let item = p.videos[0].layers.last!.items[0]
        return (p, vid, words, item)
    }

    func cues(_ p: Project, _ item: Item) -> [CaptionCue] {
        let current = p.videos[0].item(item.id)!.item
        guard case .captions(let c) = current.content else { return [] }
        return CaptionCues.cues(item: current, captions: c, resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p)
    }

    @Test func captionsFollowSentencesCorrectionsAndCuts() throws {
        var (p, vid, words, item) = try captioned()
        #expect(p.videos[0].layers.last!.kind == .caption)
        #expect(cues(p, item).map(\.text) == ["w2 w3 w4", "w5 w6"])
        #expect(cues(p, item)[0].words.count == 3)
        // A correction shows up; a cut inside removes the word and moves the rest.
        p.transcripts[0].words[3].text = "W3"
        try p.apply(.deleteWords(vid, from: words[5].id, through: words[5].id))
        let after = cues(p, item)
        #expect(after.map(\.text) == ["w2 W3 w4", "w6"])
        #expect(abs(after[1].time.start - 7.5) < 0.001)      // w6 moved 1.5 s earlier
    }

    @Test func secondCaptionsOnSameLayerUnlessOverlapping() throws {
        var (p, vid, words, _) = try captioned()
        try p.apply(.addCaptions(vid, from: words[8].id, through: words[9].id, Captions()))
        #expect(p.videos[0].layers.count == 1)
        try p.apply(.addCaptions(vid, from: words[0].id, through: words[3].id, Captions()))
        #expect(p.videos[0].layers.count == 2)                 // overlaps w2–w3: a new layer
    }

    @Test func translationReplacesSentencesAndGoesStaleOnEdits() throws {
        var (p, vid, words, item) = try captioned()
        for i in p.transcripts[0].words.indices { p.transcripts[0].words[i].language = .cs }
        guard case .captions(var c) = item.content else { Issue.record(); return }
        c.translateTo = .en
        var translated = item
        translated.content = .captions(c)
        try p.apply(.updateItem(vid, translated))
        let resolved = ResolvedVideo(project: p, video: p.videos[0])
        #expect(CaptionCues.untranslated(item: translated, captions: c, resolved: resolved, project: p).map(\.text)
                == ["w2 w3 w4", "w5 w6"])
        c.translations = ["w2 w3 w4": "One two three", "w5 w6": "Four five"]
        translated.content = .captions(c)
        try p.apply(.updateItem(vid, translated))
        #expect(cues(p, item).map(\.text) == ["One two three", "Four five"])
        #expect(Subtitles.translatedCues(project: p, video: p.videos[0], language: .en).count == 2)
        // Cutting w6 changes the second sentence: it shows as spoken until translated again.
        try p.apply(.deleteWords(vid, from: words[6].id, through: words[6].id))
        #expect(cues(p, item).map(\.text) == ["One two three", "w5"])
    }

    @Test func longTranslationSplitsAcrossSpokenCues() {
        let pieces = CaptionCues.split("This is a fairly long sentence in English", into: 2, maxCharacters: 84)
        #expect(pieces.count == 2)
        #expect(pieces.joined(separator: " ") == "This is a fairly long sentence in English")
        #expect(abs(pieces[0].count - pieces[1].count) < 12)
        #expect(CaptionCues.split("Short", into: 3, maxCharacters: 84) == ["Short", "", ""])
    }

    @Test func aTypedTranslationIsShownEvenForASentenceHeardInTheTargetLanguage() throws {
        // The test words are tagged English; a sentence mistaken for English (really Czech)
        // gets the English typed in the inspector.
        var (p, vid, _, item) = try captioned()
        var changed = item
        guard case .captions(var c) = item.content else { Issue.record("not captions"); return }
        c.translateTo = .en
        let r = ResolvedVideo(project: p, video: p.videos[0])
        let found = try #require(CaptionCues.sentence(at: 3.5, item: item, captions: c, resolved: r, project: p))
        #expect(found.sentence.text == "w2 w3 w4" && found.translation == nil)
        #expect(found.time == TimeRange(3, 7))
        c.translations[found.sentence.text] = "Hello there friend"
        changed.content = .captions(c)
        try p.apply(.updateItem(vid, changed))
        #expect(cues(p, item).map(\.text).joined(separator: " ").hasPrefix("Hello there friend"))
        #expect(CaptionCues.sentenceStarts(item: changed, resolved: r, project: p) == [3, 7.5])
    }

    @Test func captionsSurviveSaving() throws {
        let (p, _, _, item) = try captioned()
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        #expect(back.videos[0].item(item.id)?.item.content == item.content)
    }
}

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

@Suite struct FindReplaceTests {
    /// A transcript saying: "Check, the check republic. I'm checking it."
    private func project() -> (Project, [Word]) {
        var (p, _, _) = makeSimpleProject()
        let texts = ["Check,", "the", "check", "republic.", "I'm", "checking", "it."]
        let words = texts.enumerated().map { i, t in
            Word(text: t, range: TimeRange(Double(i), Double(i) + 0.8), language: .en, paragraphStart: i == 0)
        }
        p.transcripts[0].words = words
        return (p, words)
    }

    @Test func findsWholeWordsIgnoringCaseAndPunctuation() {
        let (p, words) = project()
        let m = FindReplace(query: "check").matches(in: p)
        #expect(m.map(\.words) == [[words[0].id], [words[2].id]])
        #expect(FindReplace(query: "check", matchCase: true).matches(in: p).count == 1)
        #expect(FindReplace(query: "check", wholeWords: false).matches(in: p).count == 3)
    }

    @Test func replaceAllKeepsPunctuationAndCapitals() throws {
        var (p, words) = project()
        let ops = FindReplace(query: "check").corrections(in: p, replacement: "czech")
        for op in ops { try p.apply(op) }
        let t = p.transcripts[0].words
        #expect(t[0].text == "Czech,")              // capital and comma kept
        #expect(t[2].text == "czech")
        #expect(t[0].range == words[0].range)       // text only: timing unchanged
        #expect(t[0].originalText == "Check,")
    }

    @Test func phrasesAndInsideWords() throws {
        var (p, _) = project()
        for op in FindReplace(query: "check republic").corrections(in: p, replacement: "Czech Republic") { try p.apply(op) }
        #expect(p.transcripts[0].words[2].text == "Czech" && p.transcripts[0].words[3].text == "Republic.")
        for op in FindReplace(query: "check", wholeWords: false).corrections(in: p, replacement: "Czech") { try p.apply(op) }
        #expect(p.transcripts[0].words[5].text == "Czeching")
        // Fewer replacement words than the phrase: nothing to do (a word can't be emptied).
        #expect(FindReplace(query: "Czech Republic").corrections(in: p, replacement: "Czechia").isEmpty)
        #expect(FindReplace(query: "Czech Republic").replacementTooShort("Czechia"))
    }
}

@Suite struct VocabularyTests {
    @Test func promptListsTerms() {
        var v = Vocabulary()
        #expect(v.prompt == nil)
        v.add("Czech", misheardAs: ["check", "Czech"])      // the term itself isn't a mishearing
        v.add("Brno")
        #expect(v.prompt == "Czech, Brno.")
        #expect(v.entries[0].misheardAs == ["check"])
        v.add("Czech", misheardAs: ["chek"])                 // same term: adds to its list
        #expect(v.entries.count == 2 && v.entries[0].misheardAs == ["check", "chek"])
    }

    @Test func correctsNewTranscriptsKeepingWhatWasHeard() {
        var v = Vocabulary()
        v.add("Czech", misheardAs: ["check"])
        v.add("Czech Republic", misheardAs: ["check republic"])
        var words = ["Check,", "the", "check", "republic."].enumerated().map { i, t in
            Word(text: t, range: TimeRange(Double(i), Double(i) + 0.5), language: .en)
        }
        let n = v.correct(&words)
        #expect(n == 2)        // "Check," and "check" ("check republic" already fixed by then)
        #expect(words.map(\.text) == ["Czech,", "the", "Czech", "republic."])
        #expect(words[0].originalText == "Check,")
    }

    @Test func correctionsForAnExistingProject() throws {
        var (p, _, _) = makeSimpleProject()
        var v = Vocabulary()
        v.add("Prague", misheardAs: ["w3"])
        let ops = v.corrections(in: p)
        #expect(ops.count == 1)
        for op in ops { try p.apply(op) }
        #expect(p.transcripts[0].words[3].text == "Prague")
    }
}

@Suite struct ChapterTests {
    /// Titles at 3 s ("Why"), 7.5 s ("How\nit works") and 12 s (not a chapter) on the simple project.
    private func project() -> (Project, ResolvedVideo) {
        var (p, vid, words) = makeSimpleProject()
        func title(_ w: Int, _ text: String, chapter: Bool? = nil) -> Item {
            var i = Item(start: .word(words[w].id, edge: .start, offset: 0), end: .word(words[w].id, edge: .end, offset: 0),
                         content: .title(text: text, style: "Wide bar"))
            i.chapter = chapter
            return i
        }
        let layer = Layer(name: "Titles", kind: .title, items: [title(2, "Why"), title(5, "How\nit works"), title(8, "Hi", chapter: false)])
        try? p.apply(.addLayer(vid, layer))
        return (p, ResolvedVideo(project: p, video: p.videos[0]))
    }

    @Test func titlesBecomeChaptersWithAnIntro() {
        let (_, r) = project()
        let c = Chapters.list(r)
        #expect(c.map(\.name) == ["Intro", "Why", "How it works"])
        #expect(Chapters.text(c, duration: r.duration) == "0:00 Intro\n0:03 Why\n0:07 How it works")
        // 3 → 7.5 → end at 15: the middle ones are under 10 s.
        #expect(Chapters.problems(c, duration: r.duration).count == 1)
    }

    @Test func longVideosUseHours() {
        #expect(Chapters.stamp(3725, long: true) == "1:02:05")
        #expect(Chapters.stamp(65, long: false) == "1:05")
    }
}

@Suite struct AudioEnvelopeTests {
    private func music(fadeIn: Double? = nil, fadeOut: Double? = nil, duck: Double? = nil) -> Item {
        var i = Item(start: .absolute(0), end: .absolute(20), content: .sound(name: "m"))
        i.fadeIn = fadeIn; i.fadeOut = fadeOut; i.duck = duck
        return i
    }

    @Test func fadesInAndOut() {
        let item = music(fadeIn: 2, fadeOut: 4)
        let span = TimeRange(10, 30)
        #expect(AudioEnvelope.gain(at: 10, span: span, item: item, speech: []) == 0)
        #expect(abs(AudioEnvelope.gain(at: 11, span: span, item: item, speech: []) - 0.5) < 1e-9)
        #expect(AudioEnvelope.gain(at: 20, span: span, item: item, speech: []) == 1)
        #expect(abs(AudioEnvelope.gain(at: 28, span: span, item: item, speech: []) - 0.5) < 1e-9)
        #expect(AudioEnvelope.points(span: span, item: item, speech: []).map(\.time) == [10, 12, 26, 30])
    }

    @Test func fadesNeverOverlap() {
        // 10 s fades on a 4 s item: each becomes 2 s.
        let p = AudioEnvelope.points(span: TimeRange(0, 4), item: music(fadeIn: 10, fadeOut: 10), speech: [])
        #expect(p.map(\.time) == [0, 2, 4])
        #expect(p.map(\.gain) == [0, 1, 0])
    }

    @Test func ducksUnderSpeech() {
        let item = music(duck: 0.3)
        let span = TimeRange(0, 20), speech = [TimeRange(5, 8)]
        #expect(AudioEnvelope.gain(at: 2, span: span, item: item, speech: speech) == 1)
        #expect(abs(AudioEnvelope.gain(at: 6, span: span, item: item, speech: speech) - 0.3) < 1e-9)
        // Halfway through the release, halfway back up.
        let mid = AudioEnvelope.gain(at: 8 + AudioEnvelope.duckRelease / 2, span: span, item: item, speech: speech)
        #expect(abs(mid - 0.65) < 1e-9)
        #expect(AudioEnvelope.gain(at: 12, span: span, item: item, speech: speech) == 1)
        let times = AudioEnvelope.points(span: span, item: item, speech: speech).map(\.time)
        #expect(times == [0, 5 - AudioEnvelope.duckAttack, 5, 8, 8 + AudioEnvelope.duckRelease, 20])
    }

    @Test func speechJoinsShortPausesAndSkipsMutedScenes() {
        // Ten words with 0.5 s pauses: one long stretch of speech.
        var (p, vid, _) = makeSimpleProject()
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(AudioEnvelope.speech(r).count == 1)
        // Muted, nothing to duck under.
        let seg = p.videos[0].spine[0].id
        try? p.apply(.setSceneVolume(vid, seg, 0))
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(AudioEnvelope.speech(r).isEmpty)
    }

    @Test func oldProjectsLoadWithoutTheNewFields() throws {
        let item = music()
        let data = try JSONEncoder().encode(item)
        let back = try JSONDecoder().decode(Item.self, from: data)
        #expect(back.fadeIn == nil && back.duck == nil)
        #expect(!AudioEnvelope.varies(back))
    }
}

@MainActor @Suite struct VoiceCleanupTests {
    @Test func switchingOnAndOffIsUndoable() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        try editor.apply(.setVoiceCleanup(id, VoiceCleanup(studioSound: 0.9)), label: "Studio Sound")
        #expect(editor.project.source(id)?.voice?.cacheKey == "s90")
        // Nothing switched on is stored as off.
        try editor.apply(.setVoiceCleanup(id, VoiceCleanup()), label: "Off")
        #expect(editor.project.source(id)?.voice == nil)
        editor.undo()
        #expect(editor.project.source(id)?.voice?.studioSound == 0.9)
        #expect(VoiceCleanup(studioSound: 0.5, compress: true).cacheKey == "s50-c")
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

@MainActor @Suite struct FixSyncTests {
    @Test func pictureDelayIsUndoableAndKeepsTheTranscript() throws {
        let (p, _, _) = makeSimpleProject()
        let editor = Editor(project: p)
        let id = p.sources[0].id
        let words = p.transcripts.first?.words.map(\.range)
        try editor.apply(.setPictureDelay(id, 0.35), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == 0.35)
        // Only the picture moves: the words (sound) keep their times.
        #expect(editor.project.transcripts.first?.words.map(\.range) == words)
        // Too big is held to a second; zero is stored as "in sync".
        try editor.apply(.setPictureDelay(id, 5), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == 1)
        try editor.apply(.setPictureDelay(id, 0), label: "Fix sync")
        #expect(editor.project.source(id)?.pictureDelay == nil)
        editor.undo()
        #expect(editor.project.source(id)?.pictureDelay == 1)
        // Saved and read back.
        let data = try JSONEncoder().encode(editor.project)
        #expect(try JSONDecoder().decode(Project.self, from: data).source(id)?.pictureDelay == 1)
    }
}

@Suite struct LoudnessTests {
    /// Stereo sine, `seconds` long, at `dBFS` (peak), followed by `silence` seconds.
    private func sine(_ dBFS: Double, seconds: Double, silence: Double = 0, hz: Double = 997) -> [Float] {
        let a = Float(pow(10, dBFS / 20)), n = Int(seconds * 48_000), quiet = Int(silence * 48_000)
        var out = [Float](repeating: 0, count: 2 * (n + quiet))
        for i in 0..<n {
            let x = a * Float(sin(2 * Double.pi * hz * Double(i) / 48_000))
            out[2 * i] = x; out[2 * i + 1] = x
        }
        return out
    }

    @Test func ebuReferenceSineMeasuresMinus23() {
        // EBU Tech 3341 test 1: stereo 1 kHz sine at −23 dBFS reads −23.0 LUFS.
        var m = LoudnessAnalyzer()
        m.add(sine(-23, seconds: 20))
        #expect(abs(m.integrated! - -23) < 0.1)
        #expect(abs(m.peakDB - -23) < 0.01)
    }

    @Test func pausesDontCount() {
        var m = LoudnessAnalyzer()
        m.add(sine(-23, seconds: 10, silence: 10))
        #expect(abs(m.integrated! - -23) < 0.1)
        var quiet = LoudnessAnalyzer()
        quiet.add([Float](repeating: 0, count: 96_000))
        #expect(quiet.integrated == nil)
    }

    @Test func normalisesToTargetUnderTheCeiling() {
        // A quiet mix (−30) with a loud click every second: turned up to −14, peaks held at −1.5.
        var samples = sine(-30, seconds: 10)
        for s in stride(from: 24_000, to: samples.count / 2, by: 48_000) { samples[2 * s] = 0.9; samples[2 * s + 1] = -0.9 }
        var m = LoudnessAnalyzer()
        m.add(samples)
        let n = m.normalizer(target: -14, ceiling: -1.5)!
        samples.withUnsafeMutableBufferPointer { n.apply($0.baseAddress!, frames: $0.count / 2, channels: 2, firstFrame: 0) }
        var after = LoudnessAnalyzer()
        after.add(samples)
        #expect(abs(after.integrated! - -14) < 0.5)
        #expect(after.peakDB <= -1.5 + 0.001)
    }
}

@Suite struct SceneLevelTests {
    @Test func bringsScenesToTheMiddleOne() {
        // −20, −26, −23 twice (the middle), −40 (only turned up as far as allowed), silent.
        let v = SceneLevels.volumes(loudness: [-20, -26, -23, -40, -23, nil])
        #expect(v[0] == 0.71)        // −3 dB
        #expect(v[1] == 1.41)        // +3 dB
        #expect(v[2] == 1)
        #expect(v[3] == 2)           // capped at +6 dB
        #expect(v[4] == 1)
        #expect(v[5] == nil)
    }

    @Test func measuresOnlyTheSceneParts() {
        // 10 s at one level then 10 s 6 dB quieter, as 100 ms steps.
        let loud = [Double](repeating: 0.01, count: 100), quiet = [Double](repeating: 0.0025, count: 100)
        let steps = loud + quiet
        let a = SceneLevels.loudness(steps: steps, ranges: [TimeRange(0, 10)])!
        let b = SceneLevels.loudness(steps: steps, ranges: [TimeRange(10, 20)])!
        #expect(abs((a - b) - 6.02) < 0.01)
    }
}

extension Fragment.Paste {
    var tuple: ([EditOperation], [ItemID]) { (ops, items) }
}

@Suite struct FragmentTests {
    /// A title at 3–6 s and a sound at 3–4 s on their own layers (words start every 1.5 s).
    func titleAndBoom() throws -> (Project, VideoID, Item, Item, SourceMedia) {
        var (p, vid, _) = makeSimpleProject()
        let boom = SourceMedia(name: "boom.wav", location: .referenced(path: "/lib/boom.wav", bookmark: nil),
                               kind: .audio, duration: 1, fps: 0, pixelWidth: 0, pixelHeight: 0)
        let titles = Layer(name: "Titles", kind: .title), sounds = Layer(name: "Sounds", kind: .sound)
        let title = Item(start: .absolute(3), end: .absolute(6), content: .title(text: "Hi", style: "Bold"))
        var sound = Item(start: .absolute(3), end: .absolute(4), content: .media(boom.id, speechLocked: false))
        sound.volume = 0.5
        try p.apply(.addSource(boom))
        try p.apply(.addLayer(vid, titles)); try p.apply(.addLayer(vid, sounds))
        try p.apply(.insertItem(vid, titles.id, title)); try p.apply(.insertItem(vid, sounds.id, sound))
        return (p, vid, title, sound, boom)
    }

    func times(_ p: Project, _ ids: [ItemID]) -> [TimeRange] {
        let r = ResolvedVideo(project: p, video: p.videos[0])
        return ids.compactMap { r.itemTimes[$0] }
    }

    @Test func pasteKeepsTheTimingBetweenItems() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [sound.id, title.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        #expect(fragment.parts.map(\.layerName) == ["Titles", "Sounds"])      // back to front
        #expect(fragment.length == 3)

        // Pasted twice (QUICK-007): both land on the layers they came from, which have room.
        for at in [8.0, 12.0] {
            let (ops, ids) = fragment.pasteOperations(into: p, video: vid, at: at).tuple
            for op in ops { try p.apply(op) }
            #expect(times(p, ids).map { ($0.start * 1000).rounded() / 1000 } == [at, at])
            #expect(times(p, ids).map(\.duration).map { ($0 * 1000).rounded() / 1000 } == [3, 1])
        }
        #expect(p.videos[0].layers.count == 2)
        #expect(p.videos[0].layers.map(\.items.count) == [3, 3])
        #expect(p.sources.count == 2)                                         // the sound wasn't added again
        // The copy keeps the item's settings, with a new id, attached to the word spoken there.
        let pasted = try #require(p.videos[0].layers[1].items.last)
        #expect(pasted.volume == 0.5 && pasted.id != sound.id)
        if case .word = pasted.start {} else { Issue.record("not attached to a word") }
    }

    @Test func overlappingPasteGoesOnANewLayer() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let (ops, _) = fragment.pasteOperations(into: p, video: vid, at: 3.5).tuple   // overlaps both
        for op in ops { try p.apply(op) }
        #expect(p.videos[0].layers.map(\.kind) == [.title, .sound, .title, .sound])
    }

    @Test func fittingToASelectionStretchesTitlesOnly() throws {
        var (p, vid, title, sound, _) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let (ops, ids) = fragment.pasteOperations(into: p, video: vid, at: 0, fitting: TimeRange(7.5, 13.5)).tuple
        for op in ops { try p.apply(op) }
        let t = times(p, ids)
        #expect(t[0] == TimeRange(7.5, 13.5))          // the title covers the selection
        #expect(t[1].start == 7.5 && abs(t[1].duration - 1) < 1e-9)   // the sound keeps its length
    }

    @Test func pastingIntoAnotherProjectAddsTheFile() throws {
        let (p, _, title, sound, boom) = try titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        var (other, vid, _) = makeSimpleProject()
        let (ops, ids) = fragment.pasteOperations(into: other, video: vid, at: 1.5, group: GroupID(), comboName: "Boom").tuple
        for op in ops { try other.apply(op) }
        #expect(other.source(boom.id)?.name == "boom.wav")
        #expect(times(other, ids).count == 2)
        let items = other.videos[0].layers.flatMap(\.items)
        #expect(Set(items.compactMap(\.groupID)).count == 1 && items.allSatisfy { $0.comboName == "Boom" })
    }

    @Test func captionsAreNotCopied() throws {
        let (p, _, _, _, _) = try titleAndBoom()
        var q = p
        let layer = Layer(name: "Captions", kind: .caption)
        let caption = Item(start: .absolute(0), end: .absolute(5), content: .captions(Captions()))
        try q.apply(.addLayer(q.videos[0].id, layer)); try q.apply(.insertItem(q.videos[0].id, layer.id, caption))
        #expect(Fragment(items: [caption.id], resolved: ResolvedVideo(project: q, video: q.videos[0]), project: q) == nil)
    }
}

@Suite struct ComboTests {
    @Test func searchFindsWordsAndPutsRecentFirst() throws {
        let empty = Fragment(parts: [])
        var a = Combo(name: "Title + quiet boom", fragment: empty)
        var b = Combo(name: "Lower third + whoosh", fragment: empty)
        let c = Combo(name: "Chapter card", fragment: empty)
        a.created = Date(timeIntervalSince1970: 100); b.created = Date(timeIntervalSince1970: 200)
        #expect(Combo.search([a, b], for: "").map(\.name) == ["Lower third + whoosh", "Title + quiet boom"])
        a.lastUsed = Date(timeIntervalSince1970: 300)                 // used since: first now
        #expect(Combo.search([a, b], for: "").map(\.name) == ["Title + quiet boom", "Lower third + whoosh"])
        #expect(Combo.search([a, b, c], for: "BOOM title").map(\.name) == ["Title + quiet boom"])
        #expect(Combo.search([a, b, c], for: "zzz").isEmpty)
    }

    @Test func comboSummaryAndSaving() throws {
        let (p, _, title, sound, _) = try FragmentTests().titleAndBoom()
        let fragment = try #require(Fragment(items: [title.id, sound.id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let combo = Combo(name: "Title + boom", fragment: fragment)
        #expect(combo.summary == "Sound + title")       // front layer first (sounds were added last)
        let back = try JSONDecoder().decode(Combo.self, from: JSONEncoder().encode(combo))
        #expect(back == combo)
    }
}

@Suite struct SceneFragmentTests {
    /// Scenes 0–6 s and 6–15 s (with a crossfade into the second), and music over the first.
    func introWithMusic() throws -> (Project, VideoID, Item) {
        var (p, vid, _) = makeSimpleProject()
        try p.apply(.split(vid, at: 6))
        try p.apply(.setTransition(vid, p.videos[0].spine[1].id, Transition(kind: .crossfade, duration: 0.8)))
        try p.apply(.setSceneVolume(vid, p.videos[0].spine[0].id, 0.5))
        let song = SourceMedia(name: "song.m4a", location: .referenced(path: "/lib/song.m4a", bookmark: nil),
                               kind: .audio, duration: 60, fps: 0, pixelWidth: 0, pixelHeight: 0)
        let music = Layer(name: "Music", kind: .music)
        let item = Item(start: .absolute(0), end: .absolute(6), content: .media(song.id, speechLocked: false))
        try p.apply(.addSource(song)); try p.apply(.addLayer(vid, music)); try p.apply(.insertItem(vid, music.id, item))
        return (p, vid, item)
    }

    @Test func aSceneIsPastedAtANearbyBoundaryWithItsTransitionsAndMusic() throws {
        var (p, vid, music) = try introWithMusic()
        let fragment = try #require(Fragment(items: [music.id], scenes: [p.videos[0].spine[0].id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        #expect(fragment.scenes.count == 1 && fragment.scenes[0].length == 6)
        #expect(fragment.scenes[0].transitionOut?.kind == .crossfade)

        let paste = fragment.pasteOperations(into: p, video: vid, at: 6.6)    // 0.6 s from the boundary
        for op in paste.ops { try p.apply(op) }
        #expect(paste.start == 6)
        let spine = p.videos[0].spine
        #expect(spine.count == 3)
        #expect(spine[1].id == paste.scenes[0] && spine[1].volume == 0.5 && spine[1].startsScene)
        #expect(spine[2].transition?.kind == .crossfade)                       // the transition out
        #expect(spine[1].isRepeat == true)                                     // the same footage again
        #expect(Set(ResolvedVideo(project: p, video: p.videos[0]).keptWords).count
                == ResolvedVideo(project: p, video: p.videos[0]).keptWords.count)   // each word once
        let r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 21)
        #expect(r.itemTimes[paste.items[0]].map { abs($0.start - 6) < 1e-9 && abs($0.duration - 6) < 1e-9 } == true)
    }

    @Test func farFromABoundaryTheSceneIsSplit() throws {
        var (p, vid, music) = try introWithMusic()
        let fragment = try #require(Fragment(items: [music.id], scenes: [p.videos[0].spine[0].id],
                                             resolved: ResolvedVideo(project: p, video: p.videos[0]), project: p))
        let paste = fragment.pasteOperations(into: p, video: vid, at: 10)
        for op in paste.ops { try p.apply(op) }
        #expect(paste.start == 10)
        #expect(p.videos[0].spine.count == 4)                                  // 0–6, 6–10, new, 10–15
        #expect(ResolvedVideo(project: p, video: p.videos[0]).duration == 21)
    }

    @Test func oldCombosWithoutScenesStillLoad() throws {
        let json = #"{"parts":[]}"#
        let f = try JSONDecoder().decode(Fragment.self, from: Data(json.utf8))
        #expect(f.scenes.isEmpty)
    }
}

@MainActor @Suite struct AgentRunTests {
    @Test func anAgentsCallsMergeIntoOneUndoStep() throws {
        let (p, _, words) = makeSimpleProject()
        let editor = Editor(project: p)
        let agent = Origin.agent(name: "Claude Code")
        try editor.apply(.correctWord(words[0].id, text: "user"), label: "Correct")
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "Fix one", origin: agent)
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Fix two", origin: agent)
        try editor.applyAsRun([.correctWord(words[3].id, text: "c")], label: "Fix three", origin: agent)
        #expect(editor.history.map(\.label) == ["Correct", "Fix one + 2 more"])
        editor.undo()                                    // the whole run at once
        #expect(editor.project.word(words[3].id)?.word.text == "w3")
        #expect(editor.project.word(words[1].id)?.word.text == "w1")
        #expect(editor.project.word(words[0].id)?.word.text == "user")
        // A user edit in between starts a new run.
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "Fix one", origin: agent)
        try editor.apply(.correctWord(words[5].id, text: "x"), label: "Correct")
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Fix two", origin: agent)
        #expect(editor.history.map(\.label) == ["Correct", "Fix one", "Correct", "Fix two"])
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

@MainActor @Suite struct KnownRunTests {
    @Test func eachKnownRunIsItsOwnUndoStep() throws {
        let (p, _, words) = makeSimpleProject()
        let editor = Editor(project: p)
        let origin = Origin.assistant(cost: nil)
        let first = UUID(), second = UUID()
        try editor.applyAsRun([.correctWord(words[1].id, text: "a")], label: "One", origin: origin, run: first)
        try editor.applyAsRun([.correctWord(words[2].id, text: "b")], label: "Two", origin: origin, run: first)
        try editor.applyAsRun([.correctWord(words[3].id, text: "c")], label: "Three", origin: origin, run: second)
        #expect(editor.history.map(\.label) == ["One + 1 more", "Three"])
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

@Suite struct SkillTests {
    @Test func skillsSurviveTheirFileAndPlainFilesWork() {
        let skill = Skill(name: "Shorts editing", useWhen: "making a Short", body: "- Hook first\n- Under 60 s")
        let back = Skill.parse(skill.markdown, fileName: "whatever")
        #expect(back == skill)
        #expect(skill.fileName == "Shorts editing.md")
        let plain = Skill.parse("Always zoom 111% on a new topic.", fileName: "Zooms")
        #expect(plain.name == "Zooms" && plain.useWhen.isEmpty && plain.body == "Always zoom 111% on a new topic.")
        #expect(Skill(name: "A/B: test", useWhen: "", body: "").fileName == "A-B- test.md")
    }
}

@Suite struct EndCardTests {
    /// The End Card combo goes on the end of a video as its own scene, with its two titles
    /// over it, and can be inserted again (the background file is added once).
    @Test func theEndCardComboGoesOnTheEnd() throws {
        var (p, vid, _) = makeSimpleProject()
        let card = EndCard()
        let background = SourceMedia(name: "End card background.png", location: .referenced(path: "/cards/background-EA3323.png", bookmark: nil),
                                     kind: .image, duration: 3600, fps: 30, pixelWidth: 1080, pixelHeight: 1920)
        let fragment = card.fragment(background: background, titleAt: Transform(x: 0.2, y: 0.45), subtitleAt: Transform(x: 0.3, y: 0.52))
        for op in fragment.pasteOperations(into: p, video: vid, at: 15, comboName: EndCard.comboName).ops { try p.apply(op) }
        var r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 20)
        #expect(p.videos[0].spine.last?.startsScene == true && p.videos[0].spine.last?.source == background.id)
        let titles = p.videos[0].layers.flatMap(\.items).filter { if case .title = $0.content { true } else { false } }
        #expect(titles.count == 2)
        #expect(titles.allSatisfy { r.itemTimes[$0.id].map { abs($0.start - 15) < 1e-6 && abs($0.end - 20) < 1e-6 } ?? false })
        #expect(titles.compactMap(\.titleLook).map(\.font) == ["Manrope", "Manrope"])
        // Again: the same background file.
        for op in fragment.pasteOperations(into: p, video: vid, at: 20, comboName: EndCard.comboName).ops { try p.apply(op) }
        r = ResolvedVideo(project: p, video: p.videos[0])
        #expect(r.duration == 25 && p.sources.filter { $0.kind == .image }.count == 1)
    }
}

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

@Suite struct SyncCheckTests {
    /// A clap at 2.0 s heard at once; pictures 30 a second, late by `delay`, with the hands
    /// moving faster and faster until they meet at the clap, then still.
    func clap(delay: Double, noise: Double = 0.01) -> (sound: [SyncCheck.Level], motion: [SyncCheck.Level]) {
        var sound: [SyncCheck.Level] = []
        for i in 0..<1000 {                                     // a reading every 5 ms for 5 s
            let t = Double(i) * 0.005
            let v = t >= 2.0 && t < 2.06 ? 0.8 : noise * Double((i * 7) % 5 + 1)
            sound.append(.init(time: t, value: v))
        }
        var motion: [SyncCheck.Level] = []
        for f in 0..<150 {
            let taken = Double(f) / 30 + 0.004                 // when the iPhone took it
            // Movement between this picture and the one before: hands closing in the last 0.4 s.
            let v = taken < 1.6 || taken > 2.0 + 1.0 / 30 ? 1.0 : 1 + 40 * (taken - 1.6)
            motion.append(.init(time: taken + delay, value: v))  // timed when it arrived
        }
        return (sound, motion)
    }

    @Test func measuresHowLateThePictureIs() throws {
        for delay in [0.0, 0.12, 0.35, 0.6] {
            let (s, m) = clap(delay: delay)
            let measured = try SyncCheck.pictureDelay(sound: s, motion: m)
            #expect(abs(measured - delay) < 0.035, "delay \(delay) measured \(measured)")   // within a frame
        }
    }

    @Test func noClapIsReported() {
        let quiet = (0..<500).map { SyncCheck.Level(time: Double($0) * 0.01, value: 0.02) }
        let still = (0..<150).map { SyncCheck.Level(time: Double($0) / 30, value: 1) }
        #expect(throws: SyncCheck.Failure.noClapHeard) { try SyncCheck.pictureDelay(sound: quiet, motion: still) }
        let (s, _) = clap(delay: 0.3)
        #expect(throws: SyncCheck.Failure.noClapSeen) { try SyncCheck.pictureDelay(sound: s, motion: still) }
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

@MainActor @Suite struct TranscriptLayerTests {
    /// The simple project with a 6 s voiceover at 2 s whose file says v0…v3 at 0.5, 2, 3.5, 5 s.
    private func project() throws -> (Project, VideoID, LayerID, [Word]) {
        var (p, vid, _) = makeSimpleProject()
        let voice = SourceMedia(name: "Take 1 voice", location: .recorded(relativePath: "recordings/Take 1 voice.m4a"),
                                kind: .audio, duration: 6, fps: 30, pixelWidth: 0, pixelHeight: 0)
        let words = (0..<4).map { i in
            Word(text: "v\(i)", range: TimeRange(0.5 + 1.5 * Double(i), 1.3 + 1.5 * Double(i)), language: .cs, paragraphStart: i == 0)
        }
        for op in Recordings.voiceoverOperations(voice, at: 2, footageVolume: 0, video: vid, project: p) { try p.apply(op) }
        p.transcripts.append(Transcript(source: voice.id, words: words))
        let layer = try #require(p.videos[0].layers.first).id
        try p.apply(.setTranscriptLayer(vid, layer))
        return (p, vid, layer, words)
    }

    @Test func showsTheVoiceoversWordsWhereTheyPlay() throws {
        let (p, _, _, words) = try project()
        let tokens = Script.tokens(project: p, video: p.videos[0])
        let shown = tokens.compactMap { t -> (String, TimeRange)? in if case .word(_, let s, let r) = t { (s, r) } else { nil } }
        #expect(shown.map(\.0) == ["v0", "v1", "v2", "v3"])
        #expect(abs(shown[1].1.start - 4) < 1e-9)                    // 2 s in, plus the item's start at 2 s
        #expect(Script.summary(project: p, video: p.videos[0]).words == words.count)
        // Back to the scenes' own words.
        var q = p
        try q.apply(.setTranscriptLayer(q.videos[0].id, nil))
        #expect(Script.tokens(project: q, video: q.videos[0]).contains { if case .word(_, "w0", _) = $0 { true } else { false } })
    }

    @Test func theVoiceoversWordsForAgentsWithOrWithoutTheTranscriptShowingThem() throws {
        let (p, _, _, _) = try project()
        let words = ResolvedVideo(project: p, video: p.videos[0]).voiceoverWords(project: p)
        #expect(words.map(\.word.text) == ["v0", "v1", "v2", "v3"])
        #expect(abs(words[1].time.start - 4) < 1e-9)
        // The transcript showing the scenes' words: the recorded voiceover is still found.
        var q = p
        try q.apply(.setTranscriptLayer(q.videos[0].id, nil))
        #expect(q.videos[0].hasVoiceover(in: q))
        #expect(ResolvedVideo(project: q, video: q.videos[0]).voiceoverWords(project: q).count == 4)
        // No voiceover: nothing.
        let (plain, _, _) = makeSimpleProject()
        #expect(ResolvedVideo(project: plain, video: plain.videos[0]).voiceoverWords(project: plain).isEmpty)
    }

    @Test func cuttingWordsCutsOnlyTheVoiceover() throws {
        var (p, vid, layer, _) = try project()
        let spine = p.videos[0].spine
        // Cut v1 (4.0–4.8 on the timeline): the voiceover becomes two pieces around a silence.
        let r = ResolvedVideo(project: p, video: p.videos[0])
        for op in r.cutLayer(layer, range: TimeRange(4, 4.8)) { try p.apply(op) }
        #expect(p.videos[0].spine == spine)
        let after = ResolvedVideo(project: p, video: p.videos[0])
        let items = try #require(p.videos[0].layer(layer)).items
        #expect(items.count == 2)
        let times = items.compactMap { after.itemTimes[$0.id] }.sorted { $0.start < $1.start }
        #expect(abs(times[0].start - 2) < 1e-6 && abs(times[0].end - 4) < 1e-6)
        #expect(abs(times[1].start - 4.8) < 1e-6 && abs(times[1].end - 8) < 1e-6)
        let shown = Script.tokens(project: p, video: p.videos[0]).compactMap { t -> String? in if case .word(_, let s, _) = t { s } else { nil } }
        #expect(shown == ["v0", "v2", "v3"])
        // Cutting the rest of the second piece deletes it.
        for op in after.cutLayer(layer, range: TimeRange(4.7, 9)) { try p.apply(op) }
        #expect(try #require(p.videos[0].layer(layer)).items.count == 1)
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

@MainActor @Suite struct VoiceoverCaptionTests {
    /// Captions of a voiceover show its words (not the muted scenes'), follow the voiceover
    /// when earlier footage is cut, and the spoken subtitle file uses them too.
    @Test func captionsOfAVoiceoverShowItsWords() throws {
        var (p, vid, _) = makeSimpleProject()
        let voice = SourceMedia(name: "Take 1 voice", location: .recorded(relativePath: "recordings/Take 1 voice.m4a"),
                                kind: .audio, duration: 3, fps: 30, pixelWidth: 0, pixelHeight: 0)
        let spoken = [("Ahoj", 0.2, 0.6), ("jak", 0.8, 1.2), ("se", 1.5, 2.0)].map { t, a, b in
            Word(text: t, range: TimeRange(a, b), language: .cs)
        }
        p.transcripts.append(Transcript(source: voice.id, words: spoken))
        for op in Recordings.voiceoverOperations(voice, at: 2, footageVolume: 0, video: vid, project: p) { try p.apply(op) }
        let layer = try #require(p.videos[0].layers.first).id
        try p.apply(.setTranscriptLayer(vid, layer))

        // "jak se" plays from 2.8 to 4.0 (the voiceover starts at 2).
        var captions = Captions()
        captions.layer = layer
        try p.apply(.addLayerCaptions(vid, TimeRange(2.8, 4.0), captions))
        func cueText() throws -> String {
            let r = ResolvedVideo(project: p, video: p.videos[0])
            let item = try #require(p.videos[0].layers.first { $0.kind == .caption }?.items.first)
            guard case .captions(let c) = item.content else { return "" }
            return CaptionCues.cues(item: item, captions: c, resolved: r, project: p).map(\.text).joined(separator: " ")
        }
        #expect(try cueText() == "jak se")

        // Cutting the first second of footage moves the voiceover and its captions together.
        try p.apply(.deleteRange(vid, TimeRange(0, 1)))
        #expect(try cueText() == "jak se")

        // The spoken subtitle file is the voiceover's words.
        #expect(Subtitles.cues(project: p, video: p.videos[0]).map(\.text).joined(separator: " ") == "Ahoj jak se")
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
