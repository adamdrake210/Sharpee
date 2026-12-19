import Foundation
import Testing
@testable import EditorCore

/// "Update Skill from My Changes" (AI-006): the AI's version rebuilt from the audit log, and
/// the user's changes since.
@Suite @MainActor struct SkillFeedbackTests {
    /// The simple project with an editor that keeps an audit log in memory, as the app does on disk.
    func makeLoggedEditor() -> (Editor, VideoID, [Word], () -> [Transaction]) {
        let (p, vid, words) = makeSimpleProject()
        let editor = Editor(project: p)
        var lines = Data()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        editor.onApply = { tx, _ in lines += (try! encoder.encode(tx)) + [0x0A] }
        return (editor, vid, words, { ProjectStore.readLog(lines) })
    }

    @Test func theAIsVersionIsRebuiltAndTheUsersChangesListed() throws {
        let (editor, vid, words, log) = makeLoggedEditor()
        // The AI copies the video, cuts w2–w3 and adds a title; another run cuts w8 later.
        let copy = editor.project.video(vid)!.duplicated(name: "Long-form · Monologue")
        let run = UUID(), ai = Origin.assistant(cost: nil)
        try editor.applyAsRun([.addVideo(copy)], label: "Duplicate", origin: ai, run: run)
        try editor.applyAsRun([.deleteWords(copy.id, from: words[2].id, through: words[3].id)], label: "Cut", origin: ai, run: run)
        let title = Item(start: .word(words[5].id, edge: .start, offset: 0), end: .word(words[6].id, edge: .end, offset: 0),
                         content: .title(text: "Hello", style: "Bold"))
        let layer = Layer(name: "Titles", kind: .title, items: [title])
        try editor.applyAsRun([.addLayer(copy.id, layer)], label: "Title", origin: ai, run: run)
        // The user puts w2–w3 back, cuts w7, and rewrites the title.
        try editor.apply(.restore(copy.id, source: editor.project.sources[0].id, range: TimeRange(3, 6)), label: "Restore")
        try editor.apply(.deleteWords(copy.id, from: words[7].id, through: words[7].id), label: "Cut")
        var renamed = title
        renamed.content = .title(text: "Hi there", style: "Bold")
        try editor.apply(.updateItem(copy.id, renamed), label: "Change title")
        // A later, separate AI run on the same video isn't part of the skill's edit.
        try editor.applyAsRun([.deleteWords(copy.id, from: words[9].id, through: words[9].id)], label: "Cut",
                              origin: ai, run: UUID())

        let edit = try #require(SkillFeedback.aiEdit(of: copy.id, project: editor.project, log: log()))
        #expect(edit.skill == "Monologue")
        let aiKept = ResolvedVideo(project: editor.project, video: edit.video).keptWords
        #expect(aiKept == [0, 1, 4, 5, 6, 7, 8, 9].map { words[$0].id })
        #expect(edit.video.layers.first?.items.first?.content == .title(text: "Hello", style: "Bold"))

        let changes = SkillFeedback.changes(from: edit.video, to: editor.project.video(copy.id)!, project: editor.project)
        #expect(changes.contains { $0.hasPrefix("You put back words the AI had cut") && $0.contains("\"w0 w1 [w2 w3] w4") })
        #expect(changes.contains { $0.hasPrefix("You cut words the AI had kept") && $0.contains("[w7]") })
        #expect(changes.contains { $0.hasPrefix("You cut words the AI had kept") && $0.contains("[w9]") })
        #expect(changes.contains { $0.contains("title \"Hello\"") && $0.contains("text \"Hello\" → \"Hi there\"") })
    }

    @Test func olderLogsWithoutRunIDsTakeTheAIsEditsThatFollowStraightOn() throws {
        let (p, _, words) = makeSimpleProject()
        let copy = p.videos[0].duplicated(name: "Long-form · Monologue")
        let agent = Origin.agent(name: "Claude Code"), now = Date()
        func tx(_ op: EditOperation, _ origin: Origin, _ seconds: Double) -> Transaction {
            Transaction(label: "x", origin: origin, ops: [op], timestamp: now + seconds)
        }
        let log = [
            tx(.addVideo(copy), agent, 0),
            tx(.deleteWords(copy.id, from: words[1].id, through: words[1].id), agent, 5),
            tx(.deleteWords(copy.id, from: words[3].id, through: words[3].id), .user, 30),   // the user
            tx(.deleteWords(copy.id, from: words[5].id, through: words[5].id), agent, 40),
        ]
        var project = p
        for t in log { for op in t.ops { try project.apply(op) } }
        let edit = try #require(SkillFeedback.aiEdit(of: copy.id, project: project, log: log))
        let kept = Set(ResolvedVideo(project: project, video: edit.video).keptWords)
        #expect(!kept.contains(words[1].id))
        #expect(kept.contains(words[3].id) && kept.contains(words[5].id))
    }

    @Test func aVideoTheUserMadeThemselvesHasNoAIEdit() throws {
        let (editor, vid, _, log) = makeLoggedEditor()
        let copy = editor.project.video(vid)!.duplicated(name: "Mine")
        try editor.apply(.addVideo(copy), label: "Duplicate")
        #expect(SkillFeedback.aiEdit(of: copy.id, project: editor.project, log: log()) == nil)
    }

    @Test func noChangesMeansNothingToSay() throws {
        let (p, vid, _) = makeSimpleProject()
        #expect(SkillFeedback.changes(from: p.video(vid)!, to: p.video(vid)!, project: p).isEmpty)
    }

    @Test func zoomsTheUserTookOffAreListed() throws {
        var (p, vid, _) = makeSimpleProject()
        let ai = p.video(vid)!
        try p.apply(.setRangeZoom(vid, TimeRange(3, 6), Zoom()))
        let zoomed = p.video(vid)!
        let added = SkillFeedback.changes(from: ai, to: zoomed, project: p)
        #expect(added.contains { $0.hasPrefix("You added a zoom") && $0.contains("[w2 w3]") })
        let removed = SkillFeedback.changes(from: zoomed, to: ai, project: p)
        #expect(removed.contains { $0.hasPrefix("You took off the AI's zoom") })
    }

    @Test func runIDsAreKeptInTheLog() throws {
        let (editor, vid, words, log) = makeLoggedEditor()
        let run = UUID()
        try editor.applyAsRun([.deleteWords(vid, from: words[1].id, through: words[1].id)], label: "a", origin: .agent(name: "x"), run: run)
        try editor.applyAsRun([.deleteWords(vid, from: words[3].id, through: words[3].id)], label: "b", origin: .agent(name: "x"), run: run)
        #expect(log().map(\.runID) == [run, run])
        #expect(editor.history.last?.runID == run)
        #expect(editor.history.count == 1)
    }

    @Test func thePromptCarriesTheSkillTheChangesAndTheNote() {
        let skill = Skill(name: "Monologue", useWhen: "talking head", body: "Cut every filler.")
        let text = SkillFeedback.prompt(skill: skill, changes: ["You put back words the AI had cut: \"[um]\""],
                                        note: "Ums are fine here")
        #expect(text.contains("Cut every filler."))
        #expect(text.contains("- You put back words the AI had cut"))
        #expect(text.contains("<adams_note>\nUms are fine here"))
        #expect(!SkillFeedback.prompt(skill: skill, changes: [], note: "").contains("adams_note"))
    }

    @Test func captionsMadeAgainAreOneReplacedLine() throws {
        var (p, vid, words) = makeSimpleProject()
        func captions() -> Item {
            Item(start: .word(words[0].id, edge: .start, offset: 0), end: .word(words[4].id, edge: .end, offset: 0),
                 content: .captions(Captions()))
        }
        try p.apply(.addLayer(vid, Layer(name: "Captions", kind: .caption, items: [captions()])))
        let ai = p.video(vid)!
        let layer = ai.layers[0].id
        try p.apply(.deleteItems(vid, [ai.layers[0].items[0].id]))
        try p.apply(.insertItem(vid, layer, captions()))
        let lines = SkillFeedback.changes(from: ai, to: p.video(vid)!, project: p)
        #expect(lines.count == 1)
        #expect(lines.first?.hasPrefix("You replaced the AI's captions on the \"Captions\" layer at 0:00–0:07") == true, "\(lines)")
    }

    @Test func longStretchesAreShortenedInQuotes() {
        let words = (0..<60).map { Word(text: "w\($0)", range: TimeRange(Double($0), Double($0) + 1), language: .en) }
        let quote = SkillFeedback.quoted(words, 10..<50)
        #expect(quote.hasPrefix("\"w5 w6 w7 w8 w9 [w10"))
        #expect(quote.contains("w24 … w40"))
        #expect(quote.hasSuffix("w49] w50 w51 w52 w53 w54\""))
    }
}
