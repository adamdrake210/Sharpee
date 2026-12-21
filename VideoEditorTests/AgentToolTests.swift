import AppKit
import Testing
import EditorCore
@testable import VideoEditor

/// The agent tools (AI-002, AI-003): what TestAgent and other agents rely on. Each test calls
/// tools the way an agent does and checks both the answer and the edit it made.
@MainActor
@Suite struct AgentToolListTests {
    @Test func everyToolHasAUniqueNameAndValidRequiredArguments() {
        let names = AgentTools.tools.map(\.name)
        #expect(Set(names).count == names.count)
        for tool in AgentTools.tools {
            for required in tool.required { #expect(tool.properties[required] != nil, "\(tool.name): \(required)") }
            #expect(!tool.description.isEmpty, "\(tool.name)")
        }
    }

    @Test func everyListedToolIsHandled() async {
        for tool in AgentTools.tools {
            let session = sampleSession()
            let message = await refusal(session, tool.name)
            #expect(message?.hasPrefix("There's no tool called") != true, "\(tool.name) isn't handled")
        }
        #expect(await refusal(sampleSession(), "make_coffee")?.hasPrefix("There's no tool called") == true)
    }

    /// The command bar's status line while Claude uses a tool.
    @Test func toolsSayWhatTheyreDoing() {
        #expect(AgentTools.tool("add_title")?.status([:]) == "Adding a title…")
        #expect(AgentTools.tool("add_media")?.status(["file": "logo512.png"]) == "Adding logo512.png…")
        #expect(AgentTools.tool("complete_marker")?.status(["status": "failed"]) == "Noting a marker it couldn't do…")
        #expect(AgentTools.tool("get_export")?.status([:]) == "Working…")      // no status of its own
        #expect(AgentTools.tool("make_coffee") == nil)
    }

    @Test func resultsGoBackAsSortedJSONOrText() {
        #expect(AgentTools.text(["b": 1, "a": true]) == #"{"a":true,"b":1}"#)
        #expect(AgentTools.text("Done.") == "Done.")
    }

    @Test func costsCountCacheWritesAndReads() {
        // $4 / $20 per million tokens; cache writes 1.25× input, reads 0.05×.
        let usage: [String: Any] = ["input_tokens": 1_000_000, "output_tokens": 100_000,
                                    "cache_creation_input_tokens": 1_000_000, "cache_read_input_tokens": 1_000_000]
        #expect(abs(AssistantClient.cost(usage) - (4 + 5 + 0.2 + 2)) < 0.0001)
        #expect(AssistantClient.cost(nil) == 0)
    }
}

@MainActor
@Suite struct AgentReadingToolTests {
    @Test func overviewDescribesTheOpenVideo() async throws {
        let session = sampleSession()
        let o = try await callToolForObject(session, "get_overview")
        #expect(o["project"] as? String == session.project.name)
        #expect(o["video"] as? String == session.video.name)
        #expect(abs((num(o["duration"]) ?? -1) - session.duration) < 0.01)
        let layers = try #require(o["layers"] as? [[String: Any]])
        #expect(layers.count == session.video.layers.count)
        // Item ids are ones the other tools accept.
        for layer in layers {
            for item in layer["items"] as? [[String: Any]] ?? [] {
                let id = try #require((item["id"] as? String).flatMap(UUID.init(uuidString:)))
                #expect(session.video.item(ItemID(id)) != nil)
            }
        }
        #expect((o["selection"] as? [String: Any])?["type"] as? String == "none")
        #expect(o["speech_from_voiceover"] as? Bool == false)
        #expect(o["link"] == nil)                       // the sample isn't saved anywhere
    }

    @Test func overviewShowsSelectedWords() async throws {
        let session = sampleSession()
        let words = session.resolved.keptWords
        session.selection = .words(from: words[2], through: words[4])
        let o = try await callToolForObject(session, "get_overview")
        let selection = try #require(o["selection"] as? [String: Any])
        #expect(selection["type"] as? String == "words")
        #expect(selection["from_word"] as? Int == 2 && selection["to_word"] as? Int == 4)
    }

    @Test func transcriptNumbersEveryKeptWordInPlayOrder() async throws {
        let session = sampleSession()
        let text = try #require(try await callTool(session, "get_transcript") as? String)
        let lines = text.split(separator: "\n").dropFirst()             // (a header line first)
        let words = session.resolved.keptWords
        #expect(lines.count == words.count)
        #expect(lines.first?.hasPrefix("0 ") == true)
        #expect(lines.last?.hasPrefix("\(words.count - 1) ") == true)

        // Only a stretch: the numbers stay the same as in the whole list.
        let t = try #require(session.resolved.wordTimes[words[10]])
        let part = try #require(try await callTool(session, "get_transcript", ["from": t.start, "to": t.end]) as? String)
        #expect(part.contains("\n10 "))
        #expect(!part.contains("\n0 "))
    }

    @Test func transcriptRefusesVoiceoverWordsWhenThereIsNoVoiceover() async {
        #expect(await refusal(sampleSession(), "get_transcript", ["words_from": "voiceover"]) == "This video has no voiceover.")
    }
}

@MainActor
@Suite struct AgentCutTests {
    @Test func cuttingWordsRemovesThemAsOneUndoStep() async throws {
        let session = sampleSession()
        let words = session.resolved.keptWords
        let before = session.duration
        let r = try await callToolForObject(session, "cut", ["from_word": 3, "to_word": 5])
        #expect(session.resolved.keptWords.count == words.count - 3)
        #expect(!session.resolved.keptWords.contains(words[4]))
        #expect(abs((num(r["removed_seconds"]) ?? 0) - (before - session.duration)) < 0.01)
        #expect((num(r["removed_seconds"]) ?? 0) > 0)
        #expect(session.editor.history.last?.origin == .agent(name: "TestAgent"))
        session.undo()
        #expect(session.resolved.keptWords == words)
    }

    @Test func cuttingATimeStretch() async throws {
        let session = sampleSession()
        let before = session.duration
        _ = try await callTool(session, "cut", ["from": 10.0, "to": 12.0])
        #expect(abs(session.duration - (before - 2)) < 0.05)
    }

    @Test func badCutsAreRefusedAndChangeNothing() async {
        let session = sampleSession()
        let count = session.resolved.keptWords.count
        #expect(await refusal(session, "cut", ["from_word": 5, "to_word": 3])?.contains("between 0 and") == true)
        #expect(await refusal(session, "cut", ["from_word": 0, "to_word": count])?.contains("between 0 and") == true)
        #expect(await refusal(session, "cut", ["from": 5.0, "to": 4.0]) != nil)
        #expect(await refusal(session, "cut") != nil)
        #expect(await refusal(session, "cut", ["voiceover": true, "from": 1.0, "to": 2.0]) == "This video has no voiceover.")
        #expect(session.editor.history.isEmpty)
    }

    @Test func shortenPausesShortensOnlyWhatsThere() async throws {
        let session = sampleSession()
        let before = session.duration
        // (The sample has no measured silences, so only "include_sounds" finds gaps to cut.)
        #expect(await refusal(session, "shorten_pauses", ["longer_than": 0.15, "to": 0.1]) == "Nothing to cut there.")
        let r = try await callToolForObject(session, "shorten_pauses", ["longer_than": 0.15, "to": 0.1, "include_sounds": true])
        #expect(session.duration < before)
        #expect(abs((num(r["duration"]) ?? -1) - session.duration) < 0.01)
        #expect(await refusal(session, "shorten_pauses", ["longer_than": 0.3, "to": 0.5]) != nil)
    }
}

@MainActor
@Suite struct AgentItemToolTests {
    @Test func addChangeCopyAndDeleteATitle() async throws {
        let session = sampleSession()
        let added = try await callToolForObject(session, "add_title", ["text": "Hello", "start": 5.0, "end": 8.0])
        let id = try #require((added["id"] as? String).flatMap(UUID.init(uuidString:)).map(ItemID.init))
        let time = try #require(session.resolved.itemTimes[id])
        #expect(abs(time.start - 5) < 0.05 && abs(time.end - 8) < 0.05)
        #expect(session.editor.history.last?.origin == .agent(name: "TestAgent"))

        _ = try await callTool(session, "update_item", ["id": id.uuid.uuidString, "text": "Ahoj", "start": 20.0])
        let item = try #require(session.video.item(id)?.item)
        guard case .title(let text, _) = item.content else { Issue.record("not a title"); return }
        #expect(text == "Ahoj")
        let moved = try #require(session.resolved.itemTimes[id])
        #expect(abs(moved.start - 20) < 0.05 && abs(moved.duration - 3) < 0.05)   // keeps its length

        let copied = try await callToolForObject(session, "copy_items", ["ids": [id.uuid.uuidString], "at": 40.0])
        let copies = try #require(copied["copies"] as? [String])
        #expect(copies.count == 1)
        let copy = try #require(UUID(uuidString: copies[0]).map(ItemID.init))
        #expect(abs((session.resolved.itemTimes[copy]?.start ?? -1) - 40) < 0.05)

        _ = try await callTool(session, "delete_items", ["ids": [id.uuid.uuidString, copy.uuid.uuidString]])
        #expect(session.video.item(id) == nil && session.video.item(copy) == nil)
    }

    /// update_item's stack: sending an image back puts it behind the captions and titles.
    @Test func stackMovesTheItemsLayer() async throws {
        let session = sampleSession()
        let title = Item(start: .absolute(1), end: .absolute(4), content: .title(text: "Hi", style: "default"))
        let image = Item(start: .absolute(2), end: .absolute(6), content: .image(name: "logo"))
        let sound = Item(start: .absolute(0), end: .absolute(3), content: .sound(name: "boom"))
        session.perform(.addLayer(session.videoID, Layer(name: "Titles", kind: .title, items: [title])), label: "Add")
        session.perform(.addLayer(session.videoID, Layer(name: "Images", kind: .image, items: [image])), label: "Add")
        session.perform(.addLayer(session.videoID, Layer(name: "Sounds", kind: .sound, items: [sound])), label: "Add")
        #expect(session.textUnderPictures == [title.id])

        let r = try await callToolForObject(session, "update_item", ["id": image.id.uuid.uuidString, "stack": "back"])
        #expect(session.textUnderPictures.isEmpty)
        let names = session.video.layers.map(\.name)
        #expect(names.firstIndex(of: "Images")! < names.firstIndex(of: "Titles")!)
        #expect(r["layer_from_front"] != nil)

        _ = try await callTool(session, "update_item", ["id": image.id.uuid.uuidString, "stack": "to_front"])
        #expect(session.video.layers.last?.name == "Images")

        #expect(await refusal(session, "update_item", ["id": image.id.uuid.uuidString, "stack": "up"]) == "Unknown stack up.")
        #expect(await refusal(session, "update_item", ["id": sound.id.uuid.uuidString, "stack": "back"])?.contains("no stacking") == true)
    }

    @Test func unknownItemsAndStylesAreRefused() async {
        let session = sampleSession()
        let nobody = UUID().uuidString
        #expect(await refusal(session, "update_item", ["id": nobody])?.contains("Unknown item id") == true)
        #expect(await refusal(session, "delete_items", ["ids": [nobody]])?.contains("Unknown item id") == true)
        #expect(await refusal(session, "copy_items", ["ids": [nobody], "at": 1.0]) != nil)
        #expect(await refusal(session, "add_title", ["text": ""]) == "A title needs text.")
        #expect(await refusal(session, "add_title", ["text": "Hi", "style": "Comic Sans"]) == "Unknown style Comic Sans.")
    }

    @Test func captionsOverAStretchAndTheirRefusals() async throws {
        let session = sampleSession()
        let captionLayers = { session.video.layers.filter { $0.kind == .caption }.flatMap(\.items).count }
        let before = captionLayers()
        _ = try await callTool(session, "add_captions", ["from": 0.0, "to": 10.0])
        #expect(captionLayers() > before)
        #expect(await refusal(session, "add_captions") != nil)
    }

    @Test func addingAnImageFileByPath() async throws {
        let session = sampleSession()
        let file = UserDefaults.testFolder.appending(path: "logo-\(UUID()).png")
        try tinyPNG().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let added = try await callToolForObject(session, "add_media",
                                                ["file": file.path, "start": 2.0, "end": 6.0, "position": "bottom_right", "scale": 0.15])
        let id = try #require((added["id"] as? String).flatMap(UUID.init(uuidString:)).map(ItemID.init))
        let (_, layer) = try #require(session.video.item(id))
        #expect(layer.kind == .image)
        #expect(abs((session.resolved.itemTimes[id]?.duration ?? 0) - 4) < 0.05)
        #expect(abs((num(added["scale"]) ?? 0) - 0.15) < 0.01)
        #expect(await refusal(session, "add_media", ["file": "/no/such/file.png"])?.contains("No library file") == true)
    }

    /// add_broll refuses what it can't do before searching (it needs words and a stretch inside
    /// the video), and changes nothing. (Searching and placing need Pixabay: checked live.)
    @Test func brollIsRefusedWithoutWordsOrAStretch() async throws {
        let session = sampleSession()
        let before = session.video
        #expect(await refusal(session, "add_broll", ["query": " ", "start": 1.0, "end": 4.0])?.contains("Say what the clip should show") == true)
        #expect(await refusal(session, "add_broll", ["query": "snow", "start": 3.0, "end": 3.5])?.contains("at least 1 s") == true)
        #expect(await refusal(session, "add_broll", ["query": "snow", "start": 9999.0, "end": 10003.0])?.contains("inside the video") == true)
        #expect(session.video == before)
        #expect(AgentTools.tool("add_broll")?.status(["query": "snowy street"]) == "Finding B-roll of snowy street…")
    }

    /// A 4×4 red PNG.
    func tinyPNG() throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<4 { for y in 0..<4 { rep.setColor(.red, atX: x, y: y) } }
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}

@MainActor
@Suite struct AgentVideoToolTests {
    @Test func createAShortFromWordNumbers() async throws {
        let session = sampleSession()
        let long = session.videoID
        let r = try await callToolForObject(session, "create_short",
                                            ["stretches": [["from_word": 0, "to_word": 9]], "name": "Hook"])
        #expect(r["short"] as? String == "Hook")
        #expect(session.videoID != long)                // the Short is open
        #expect(session.video.kind == .short && session.video.name == "Hook")
        #expect(session.video.canvas == .portrait)
        #expect(session.duration > 0 && session.duration < ResolvedVideo(project: session.project, video: session.project.video(long)!).duration)
    }

    @Test func badShortsAreRefused() async {
        let session = sampleSession()
        #expect(await refusal(session, "create_short", ["stretches": [] as [Any]]) == "Give at least one stretch.")
        #expect(await refusal(session, "create_short", ["stretches": [["from_word": 0, "to_word": 99999]]])?.contains("Word numbers") == true)
        #expect(await refusal(session, "create_short", ["stretches": [["from": 1.0]]]) != nil)
        #expect(session.project.videos.count == 1)
    }

    @Test func insertClipsAddsTheirLengthToTheVideo() async throws {
        let session = sampleSession()
        let before = session.duration
        let r = try await callToolForObject(session, "insert_clips",
                                            ["stretches": [["from_word": 5, "to_word": 8], ["from": 30.0, "to": 32.0]], "at": 0.0])
        let total = try #require(num(r["total_seconds"]))
        #expect(total > 2)
        #expect(abs(session.duration - (before + total)) < 0.05)
        #expect((r["copies"] as? [Any])?.count == 2)
    }

    @Test func duplicateAndSwitchVideos() async throws {
        let session = sampleSession()
        let original = session.video.name
        let r = try await callToolForObject(session, "duplicate_video", ["name": "Try 2"])
        #expect(r["copy"] as? String == "Try 2" && session.video.name == "Try 2")
        _ = try await callTool(session, "switch_video", ["name": original])
        #expect(session.video.name == original)
        #expect(await refusal(session, "switch_video", ["name": "Nope"]) != nil)
    }

    @Test func setSceneZoomAndVolume() async throws {
        let session = sampleSession()
        _ = try await callTool(session, "set_scene", ["at": 1.0, "zoom": 1.2, "volume": 0.5])
        let piece = try #require(session.scenePiece(at: 1.0)?.segment)
        #expect(abs((piece.zoom?.amount ?? 0) - 1.2) < 0.001)
        #expect(abs((piece.volume ?? 1) - 0.5) < 0.001)
        _ = try await callTool(session, "set_scene", ["at": 1.0, "zoom": 1.0])
        #expect(session.scenePiece(at: 1.0)?.segment.zoom == nil)
    }

    @Test func seekMovesThePlayhead() async throws {
        let session = sampleSession()
        _ = try await callTool(session, "seek", ["time": 12.5])
        #expect(abs(session.playhead - 12.5) < 0.001)
    }

    @Test func exportingNeedsASavedProject() async throws {
        let session = sampleSession()
        #expect(await refusal(session, "export_video")?.hasPrefix("Open or create a project") == true)
        let status = try await callToolForObject(session, "get_export")
        #expect(status["state"] as? String == "none")
    }
}

@MainActor
@Suite struct AgentMarkerAndUndoTests {
    @Test func addListAndCompleteMarkers() async throws {
        let session = sampleSession()
        let added = try await callToolForObject(session, "add_marker", ["time": 7.0, "note": "zoom here"])
        let id = try #require(added["id"] as? String)
        let list = try #require(try await callTool(session, "list_markers") as? [[String: Any]])
        #expect(list.count == 1 && list[0]["note"] as? String == "zoom here" && list[0]["status"] as? String == "todo")
        #expect(abs((num(list[0]["time"]) ?? 0) - 7) < 0.05)

        _ = try await callTool(session, "complete_marker", ["id": id, "status": "done", "reply": "Zoomed in"])
        let marker = try #require(session.video.markers.first)
        #expect(marker.status == .done && marker.reply == "Zoomed in")
        #expect(await refusal(session, "complete_marker", ["id": UUID().uuidString])?.contains("Unknown marker") == true)
        #expect(await refusal(session, "add_marker", ["time": 1.0, "note": "  "]) == "Give a time and a note.")
    }

    @Test func oneRunsEditsAreOneUndoStep() async throws {
        let session = sampleSession()
        let run = UUID()
        _ = try await callTool(session, "add_marker", ["time": 1.0, "note": "one"], run: run)
        _ = try await callTool(session, "add_marker", ["time": 2.0, "note": "two"], run: run)
        #expect(session.video.markers.count == 2)
        session.undo()
        #expect(session.video.markers.isEmpty)
    }

    @Test func undoOnlyUndoesTheAgentsOwnLastChange() async throws {
        let session = sampleSession()
        _ = try await callTool(session, "add_marker", ["time": 1.0, "note": "mine"])
        _ = try await callTool(session, "undo")
        #expect(session.video.markers.isEmpty)

        session.perform(.addMarker(session.videoID, Marker(at: .absolute(3), note: "the user's")), label: "Add marker")
        #expect(await refusal(session, "undo")?.contains("wasn't made by this agent") == true)
        #expect(session.video.markers.count == 1)
        // Another agent can't undo TestAgent's work either.
        _ = try await callTool(session, "add_marker", ["time": 1.0, "note": "TestAgent's"])
        do { _ = try await callTool(session, "undo", agent: "Claude Code"); Issue.record("should refuse") } catch {}
        #expect(session.video.markers.count == 2)
    }

    @Test func skillsAndLibraryAreEmptyInTests() async throws {
        // (The tests have their own empty library and skills folder, never the user's.)
        let library = try await callToolForObject(sampleSession(), "list_library")
        #expect((library["media"] as? [Any])?.isEmpty == true)
        #expect(await refusal(sampleSession(), "read_skill", ["name": "No such skill"])?.hasPrefix("No skill called") == true)
    }
}
