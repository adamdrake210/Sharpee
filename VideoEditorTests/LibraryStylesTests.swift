import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Caption styles and text animations in the library (LIB-009): using them from the sidebar
/// on what's selected, saving a title's animation, and the agent tools that name them.
@MainActor @Suite(.serialized) struct LibraryStylesTests {
    private func selectWords(_ session: EditorSession, _ a: Int, _ b: Int) {
        let words = session.resolved.keptWords
        session.selection = .words(from: words[a], through: words[b])
    }

    /// Two titles, both selected.
    private func twoSelectedTitles(_ session: EditorSession) throws -> [ItemID] {
        var ids: [ItemID] = []
        for i in [2, 10] {
            selectWords(session, i, i + 2)
            session.addTitle(text: "Title \(i)")
            guard case .item(let id) = session.selection else { throw Failure() }
            ids.append(id)
        }
        session.select(items: Set(ids))
        return ids
    }
    struct Failure: Error {}

    /// A captions item that wasn't in `before` (the sample project already has captions).
    private func newCaptions(_ session: EditorSession, before: Set<ItemID>) -> Item? {
        session.video.layers.flatMap(\.items).first { item in
            guard !before.contains(item.id), case .captions = item.content else { return false }
            return true
        }
    }

    private func itemIDs(_ session: EditorSession) -> Set<ItemID> { Set(session.video.layers.flatMap(\.items).map(\.id)) }

    @Test func anAnimationGoesOnEverySelectedTitleInOneStepAndOnNewTitles() throws {
        let session = sampleSession()
        EditorSession.lastTitleAnimation = (.pop, .fade)
        let ids = try twoSelectedTitles(session)
        let typewriter = try #require(TextAnimationLibrary.template(named: "Typewriter"))
        #expect(session.useAnimation(typewriter) == 2)
        for id in ids {
            let item = try #require(session.video.item(id)?.item)
            #expect(item.animateIn == .typewriter && item.animateOut == .fade)
        }
        #expect(EditorSession.lastTitleAnimation.in == .typewriter)
        session.undo()
        #expect(ids.allSatisfy { session.video.item($0)?.item.animateIn == .pop })   // one undo step for both
        #expect(session.useAnimation(TextAnimationLibrary.template(named: "pop")!) == 0)   // already Pop
    }

    @Test func withNothingSelectedAnAnimationIsForNewTitles() throws {
        let session = sampleSession()
        let before = session.video.layers.flatMap(\.items).count
        session.useAnimation(try #require(TextAnimationLibrary.template(named: "Slide up")))
        #expect(session.video.layers.flatMap(\.items).count == before)
        session.addTitle(text: "New")
        guard case .item(let id) = session.selection else { Issue.record("no title"); return }
        #expect(session.video.item(id)?.item.animateIn == .slide)
    }

    @Test func aTitlesAnimationCanBeSavedToTheLibrary() throws {
        let session = sampleSession()
        let id = try twoSelectedTitles(session)[0]
        var item = try #require(session.video.item(id)?.item)
        item.animateIn = .blur; item.animateOut = nil
        session.updateItem(item, label: "test")
        #expect(TextAnimationLibrary.template(in: .blur, out: nil) == nil)
        let saved = session.saveAnimation(of: try #require(session.video.item(id)?.item))
        #expect(saved.name == "Blur in")
        #expect(TextAnimationLibrary.template(in: .blur, out: nil) == saved)
        TextAnimationLibrary.delete(saved.name)
        #expect(TextAnimationLibrary.template(named: "Blur in") == nil)
    }

    @Test func aCaptionStyleCaptionsTheSelectedWordsOrRestylesSelectedCaptions() throws {
        let session = sampleSession()
        let boxed = try #require(CaptionLibrary.style(named: CaptionStyle.boxed.name))
        selectWords(session, 3, 8)
        #expect(session.canUseCaptionStyle)
        let before = itemIDs(session)
        session.useCaptionStyle(boxed)
        let item = try #require(newCaptions(session, before: before))
        guard case .captions(let c) = item.content else { Issue.record("not captions"); return }
        #expect(c.style == boxed)
        // Now the new captions are selected: another style restyles them, adding nothing.
        #expect(session.selectedCaptions.map(\.id) == [item.id])
        let count = session.video.layers.flatMap(\.items).count
        session.useCaptionStyle(.bold)
        guard case .captions(let after) = session.video.item(item.id)?.item.content else { Issue.record("gone"); return }
        #expect(after.style == .bold)
        #expect(session.video.layers.flatMap(\.items).count == count)
    }

    // MARK: Agent tools

    @Test func listLibraryNamesCaptionStylesAndAnimations() async throws {
        let o = try await callToolForObject(sampleSession(), "list_library")
        #expect((o["caption_styles"] as? [String])?.contains(CaptionStyle.clean.name) == true)
        let animations = try #require(o["text_animations"] as? [[String: Any]])
        #expect(animations.contains { $0["name"] as? String == "Pop" && $0["does"] as? String == "Pop in · Fade out" })
    }

    @Test func agentTitlesAndCaptionsTakeALibraryAnimationOrStyle() async throws {
        let session = sampleSession()
        let title = try await callToolForObject(session, "add_title", ["text": "Hi", "start": 2, "end": 5, "animation": "zoom"])
        let id = try #require((title["id"] as? String).flatMap(UUID.init(uuidString:)).map(ItemID.init))
        #expect(session.video.item(id)?.item.animateIn == .zoom)
        try await callTool(session, "update_item", ["id": id.uuid.uuidString, "animation": "Drop down"])
        #expect(session.video.item(id)?.item.animateIn == .drop)

        let words = session.resolved.keptWords.compactMap { session.resolved.wordTimes[$0] }
        let before = itemIDs(session)
        try await callTool(session, "add_captions", ["from": words[3].start, "to": words[8].end, "style": "boxed"])
        let captions = try #require(newCaptions(session, before: before))
        guard case .captions(let c) = captions.content else { Issue.record("not captions"); return }
        #expect(c.style.name == CaptionStyle.boxed.name)
        try await callTool(session, "update_item", ["id": captions.id.uuid.uuidString, "caption_style": CaptionStyle.bold.name])
        guard case .captions(let after) = session.video.item(captions.id)?.item.content else { Issue.record("gone"); return }
        #expect(after.style.name == CaptionStyle.bold.name)
    }

    @Test func agentRefusesUnknownNamesAndWrongItems() async throws {
        let session = sampleSession()
        #expect(await refusal(session, "add_title", ["text": "Hi", "animation": "Spin"])?.contains("No text animation called") == true)
        #expect(await refusal(session, "add_captions", ["whole_video": true, "style": "Comic"])?.contains("No caption style called") == true)
        let title = try await callToolForObject(session, "add_title", ["text": "Hi"])
        let id = try #require(title["id"] as? String)
        #expect(await refusal(session, "update_item", ["id": id, "caption_style": "Boxed"]) == "caption_style is for captions items.")
    }
}
