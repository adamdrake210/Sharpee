import Foundation
import Testing
@testable import EditorCore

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

    /// An English video with Czech subtitles exports a .cs.srt (not only English ones).
    @Test func czechSubtitlesGetTheirOwnFile() throws {
        var (p, vid, _, item) = try captioned()
        #expect(Subtitles.translatedFiles(project: p, video: p.videos[0]).isEmpty)
        guard case .captions(var c) = item.content else { Issue.record(); return }
        c.translateTo = .cs
        c.translations = ["w2 w3 w4": "Jedna dvě tři", "w5 w6": "Čtyři pět"]
        var translated = item
        translated.content = .captions(c)
        try p.apply(.updateItem(vid, translated))
        let files = Subtitles.translatedFiles(project: p, video: p.videos[0])
        #expect(Array(files.keys) == [.cs])
        #expect(files[.cs]?.contains("Jedna dvě tři") == true)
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
