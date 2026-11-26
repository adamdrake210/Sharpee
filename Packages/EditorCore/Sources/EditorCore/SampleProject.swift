import Foundation

/// A made-up project that reproduces the moment shown in the design mockups: three recordings
/// (the last still transcribing), mixed English and Czech, some cuts and pauses, a zoom, and
/// title, caption, screen, image, sound and music layers. Used by the window shell until real
/// import exists, and by tests.
///
/// The media files don't exist; only the edit data is real.
public enum SampleProject {
    /// Script markup: `[1.2]` = a pause of 1.2 s, `{…}` = words that get cut, `@cs` / `@en` =
    /// language switch, a blank line = new paragraph.
    static let recording1 = """
    Hi, I'm Adam, and this channel is about learning Czech as an adult. [0.9] Today's video is a bit different, because it's about the one thing nobody warned me about.

    {Um, so, you know,} When I moved to Prague, I could order a coffee and ask for directions. [0.7] But every time I opened my mouth, people switched to English. It wasn't my grammar. It was my accent, and that's why I started learning Czech in the first place. {um, you know,} So today we're going to talk about [1.2] why Czech is so hard for English speakers. And I don't mean the grammar — well, partly the grammar — I mean the sounds.

    Take the letter ř. There's basically no other major language that has it. Czech kids often learn it last, {and honestly,} and some never really do.
    """

    static let recording2 = """
    @cs Tak jsem se ptal lidí na ulici, jestli umí říct: „Tři sta třicet tři stříbrných stříkaček.“ [0.8] @en Most of them could. I could not.

    So let's break it down, sound by sound, starting with the one that broke me. The trick, it turns out, is that it isn't an r and it isn't a ž — it's both at once.

    Put your tongue where you'd make an r, tap it — and then buzz, like the s in “pleasure.” {Okay so, where was I,} Don't worry if it sounds wrong at first. Mine did for about two years.

    @cs No, a teď ty. Řekni „řeka“. [0.6] @en That's my teacher, by the way. She was not impressed.
    """

    /// Turns the markup into timed words. Returns the words and the source ranges to cut.
    static func words(from markup: String, startLanguage: Language) -> (words: [Word], cuts: [[Int]], duration: Double) {
        var words: [Word] = []
        var cuts: [[Int]] = []
        var currentCut: [Int]?
        var t = 0.4
        var language = startLanguage
        var newParagraph = true
        var lastSpacing = 0.0

        for line in markup.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { newParagraph = true; t += 0.6; continue }
            for rawToken in trimmed.split(separator: " ").map(String.init) {
                var token = rawToken
                if token == "@cs" { language = .cs; continue }
                if token == "@en" { language = .en; continue }
                if token.hasPrefix("["), let pause = Double(token.dropFirst().dropLast()) { t += pause - lastSpacing; continue }
                if token.hasPrefix("{") { currentCut = []; token.removeFirst() }
                var endsCut = false
                if token.hasSuffix("}") { endsCut = true; token.removeLast() }

                // Rough speaking rate: longer words take longer.
                let length = 0.14 + 0.05 * Double(token.count)
                let sentenceEnd = token.last.map { ".?!“\"".contains($0) } ?? false
                var w = Word(text: token, range: TimeRange(t, t + length), language: language,
                             sentenceEnd: sentenceEnd, paragraphStart: newParagraph)
                w.id = WordID()
                if currentCut != nil { currentCut!.append(words.count) }
                words.append(w)
                newParagraph = false
                lastSpacing = sentenceEnd ? 0.32 : 0.07
                t += length + lastSpacing
                if endsCut, let c = currentCut { cuts.append(c); currentCut = nil }
            }
        }
        return (words, cuts, t + 0.5)
    }

    public static func make() -> (project: Project, transcribing: [SourceID: Double]) {
        var project = Project(name: "Why Czech is hard")

        var intro = SourceMedia(name: "intro-talking-head.mov", location: .referenced(path: "~/Movies/intro-talking-head.mov", bookmark: nil),
                                kind: .camera, duration: 0, fps: 30, pixelWidth: 3840, pixelHeight: 2160)
        intro.proxy = .ready
        var street = SourceMedia(name: "street-interviews.mov", location: .referenced(path: "~/Movies/street-interviews.mov", bookmark: nil),
                                 kind: .camera, duration: 0, fps: 30, pixelWidth: 3840, pixelHeight: 2160)
        street.proxy = .building(progress: 0.62)
        let teacher = SourceMedia(name: "teacher-call.mov", location: .referenced(path: "~/Movies/teacher-call.mov", bookmark: nil),
                                  kind: .camera, duration: 25, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        let screen = SourceMedia(name: "ipa-chart-screen.mov", location: .recorded(relativePath: "recordings/ipa-chart-screen.mov"),
                                 kind: .screen, duration: 30, fps: 60, pixelWidth: 3456, pixelHeight: 2234)

        let r1 = words(from: recording1, startLanguage: .en)
        let r2 = words(from: recording2, startLanguage: .cs)
        intro.duration = r1.duration
        street.duration = r2.duration
        project.sources = [intro, street, teacher, screen]
        project.transcripts = [Transcript(source: intro.id, words: r1.words),
                               Transcript(source: street.id, words: r2.words)]

        var video = Video(name: "Long-form")
        video.spine = [Segment(source: intro.id, range: TimeRange(0, r1.duration), blur: Blur()),
                       Segment(source: street.id, range: TimeRange(0, r2.duration), blur: Blur()),
                       Segment(source: teacher.id, range: TimeRange(0, teacher.duration))]
        project.videos = [video]

        // Apply the cuts through real operations, so the sample exercises the same code as the app.
        func cut(_ all: [Word], _ indices: [Int]) {
            guard let a = indices.first, let b = indices.last else { return }
            try? project.apply(.deleteWords(video.id, from: all[a].id, through: all[b].id))
        }
        for c in r1.cuts { cut(r1.words, c) }
        for c in r2.cuts { cut(r2.words, c) }

        // Helpers to find words by text.
        func word(_ text: String, in list: [Word], after: Int = 0) -> Word {
            list[after...].first { $0.text == text }!
        }
        let r1w = r1.words, r2w = r2.words

        // Zoom 111% on "why Czech is so hard…": split around it, then zoom the middle piece.
        if let v = project.videos.first {
            let res = ResolvedVideo(project: project, video: v)
            let zs = res.wordTimes[word("why", in: r1w).id]!.start
            let ze = res.wordTimes[word("speakers.", in: r1w).id]!.end
            try? project.apply(.split(video.id, at: zs))
            try? project.apply(.split(video.id, at: ze))
            let res2 = ResolvedVideo(project: project, video: project.videos[0])
            if let seg = res2.segment(at: (zs + ze) / 2) {
                try? project.apply(.setZoom(video.id, seg.segment.id, Zoom()))
            }
        }

        // Layers, back to front: image, screen, title, captions; then sound and music.
        let combo = GroupID()
        let rIndex = r1w.firstIndex { $0.text == "ř." }!
        let title = Item(start: .word(r1w[rIndex].id, edge: .start, offset: 0),
                         end: .word(word("it.", in: r1w, after: rIndex).id, edge: .end, offset: 0),
                         content: .title(text: "Ř — the hardest sound in Czech", style: "Bold lower · yellow"),
                         transform: Transform(x: 0.07, y: 0.85, scale: 1), groupID: combo, comboName: "Title + quiet boom")
        let boom = Item(start: .word(r1w[rIndex].id, edge: .start, offset: 0),
                        end: .word(r1w[rIndex].id, edge: .start, offset: 1.6),
                        content: .sound(name: "quiet boom"), groupID: combo, comboName: "Title + quiet boom")
        let takeIndex = r1w.firstIndex { $0.text == "Take" }!
        let image = Item(start: .word(word("hard", in: r1w).id, edge: .start, offset: 0),
                         end: .word(r1w[takeIndex].id, edge: .start, offset: 0),
                         content: .image(name: "ř-diagram.png"), transform: Transform(x: 0.55, y: 0.1, scale: 0.4))
        let soIndex = r2w.firstIndex { $0.text == "So" }!
        let screenShare = Item(start: .word(r2w[soIndex].id, edge: .start, offset: 0),
                               end: .word(word("once.", in: r2w).id, edge: .end, offset: 0),
                               content: .media(screen.id, speechLocked: true), transform: Transform(x: 0, y: 0, scale: 1))
        let capA = Item(start: .word(word("So", in: r1w).id, edge: .start, offset: 0),
                        end: .word(word("speakers.", in: r1w).id, edge: .end, offset: 0),
                        content: .caption(text: "So today we're going to talk about…", style: "Clean white"), transform: Transform(x: 0.135, y: 0.84))
        let capB = Item(start: .word(r2w[0].id, edge: .start, offset: 0),
                        end: .word(word("stříkaček.“", in: r2w).id, edge: .end, offset: 0),
                        content: .caption(text: "Tak jsem se ptal lidí na ulici…", style: "Clean white"), transform: Transform(x: 0.135, y: 0.84))
        let music = Item(start: .absolute(0), end: .absolute(7), content: .sound(name: "rock intro"))

        project.videos[0].layers = [
            Layer(name: "Image", kind: .image, items: [image]),
            Layer(name: "Screen", kind: .screen, items: [screenShare]),
            Layer(name: "Title", kind: .title, items: [title]),
            Layer(name: "Captions", kind: .caption, items: [capA, capB]),
            Layer(name: "Sounds", kind: .sound, items: [boom]),
            Layer(name: "Music", kind: .music, items: [music]),
        ]
        return (project, [teacher.id: 0.4])
    }

    /// The ID of the sample's selected title (the mockups show it selected).
    public static func titleItem(in project: Project) -> ItemID? {
        project.videos.first?.layers.first { $0.kind == .title }?.items.first?.id
    }
}
