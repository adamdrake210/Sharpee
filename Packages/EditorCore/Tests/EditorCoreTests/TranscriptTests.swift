import Foundation
import Testing
@testable import EditorCore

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
        TranscriptAssembly.tagLanguages(&words, fallback: .cs) { text in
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
