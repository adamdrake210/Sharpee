import AppKit
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// AI animations (ANIM-001, ANIM-003): the make_animation and change_animation tools, with a
/// stand-in for the AI (`AnimationStub`) and the real renderer (WebKit → HEVC with alpha).
@MainActor @Suite(.serialized) struct AnimationToolTests {
    static let endpoint = URL(string: "https://animation.stub/v1/messages")!

    /// A page that follows the rules: a green dot moving across a dark frame.
    static let goodPage = """
        <!DOCTYPE html><html><head><style>
        html,body{margin:0;width:1920px;height:1080px;overflow:hidden;background:#111111}
        #d{position:absolute;left:100px;top:500px;width:80px;height:80px;border-radius:50%;background:#2ECC40;
           animation:m 1s linear forwards}
        @keyframes m{to{transform:translateX(1500px)}}
        </style></head><body><div id="d"></div></body></html>
        """

    @Test func makingOneRefusesUnclearRequests() async {
        let s = sampleSession()
        #expect(await refusal(s, "make_animation", ["start": 1, "end": 3])?.contains("what the animation should show") == true)
        #expect(await refusal(s, "make_animation", ["request": "a dot", "start": -1, "end": 3])?.contains("inside the video") == true)
        #expect(await refusal(s, "make_animation", ["request": "a dot", "start": 2, "end": 2.5])?.contains("at least 1 s") == true)
        #expect(await refusal(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "placement": "sideways"])?.contains("full screen") == true)
        #expect(await refusal(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "style": "No such style"])?.contains("No animation style") == true)
    }

    @Test func changingOneRefusesWhatIsntAnAnimation() async throws {
        let s = sampleSession()
        #expect(await refusal(s, "change_animation", ["id": UUID().uuidString, "change": "red"])?.contains("Unknown item") == true)
        let title = try #require(s.video.layers.flatMap(\.items).first { if case .title = $0.content { true } else { false } })
        #expect(await refusal(s, "change_animation", ["id": title.id.uuid.uuidString, "change": "red"])?.contains("isn't an AI animation") == true)
    }

    @Test func anAnimationIsWrittenRenderedPlacedAndChanged() async throws {
        AnimationStub.reset(pages: [Self.goodPage, Self.goodPage.replacingOccurrences(of: "#2ECC40", with: "#FF0000")])
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint

        let made = try await callToolForObject(s, "make_animation", ["request": "a green dot crossing the frame",
                                                                     "start": 1, "end": 3, "placement": "full screen"])
        let id = try #require((made["id"] as? String).flatMap { UUID(uuidString: $0) }.map(ItemID.init))
        let (item, layer) = try #require(s.video.item(id))
        #expect(layer.name == EditorSession.animationLayerName)
        let info = try #require(item.animation)
        #expect(info.placement == .fullScreen)
        #expect(info.request == "a green dot crossing the frame")
        #expect(info.style == AnimationStyleStore.shared.defaultStyle.name)
        guard case .media(let sourceID, _) = item.content, let source = s.project.source(sourceID) else { Issue.record("no source"); return }
        #expect(source.kind == .clip)
        #expect(source.pixelWidth == 1920 && source.pixelHeight == 1080)
        #expect(source.duration > 1)
        let package = try #require(s.packageURL)
        #expect(FileManager.default.fileExists(atPath: package.appending(path: info.page).path))
        #expect(MediaFiles.url(for: source, package: package) != nil)
        // What the AI was told: the animation model, the full-screen rules, the words and timing.
        let first = try #require(AnimationStub.requests.first)
        #expect(first["model"] as? String == AssistantClient.animationModel.rawValue)
        #expect((first["system"] as? String)?.contains("WHOLE frame") == true)
        #expect(AnimationStub.userText(first).contains("a green dot crossing the frame"))
        // The overview shows it as an animation.
        let overview = try await callToolForObject(s, "get_overview")
        let items = (overview["layers"] as? [[String: Any]] ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] }
        #expect(items.contains { $0["type"] as? String == "animation" })

        // Change it (as from the inspector): the AI gets its page and the note; the item shows the
        // new video; undo goes back to the first one. (The agent's own edits are one undo step.)
        try await s.remakeAnimation(id, change: "make the dot red")
        let changed = try #require(s.video.item(id)?.item)
        #expect(changed.content != item.content)
        #expect(changed.animation?.page != info.page)
        let second = try #require(AnimationStub.requests.last)
        #expect(AnimationStub.userText(second).contains("make the dot red"))
        #expect(AnimationStub.userText(second).contains("#2ECC40"))
        s.undo()
        #expect(s.video.item(id)?.item.content == item.content)
    }

    @Test func aPageThatBreaksTheRulesIsSentBackOnce() async throws {
        let bad = Self.goodPage.replacingOccurrences(of: "</body>", with: "<script>requestAnimationFrame(()=>{})</script></body>")
        AnimationStub.reset(pages: [bad, Self.goodPage])
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint

        _ = try await callToolForObject(s, "make_animation", ["request": "a dot", "start": 1, "end": 2.5])
        #expect(AnimationStub.requests.count == 2)
        let retry = AnimationStub.userText(AnimationStub.requests[1])
        #expect(retry.contains("real clock"))
        #expect(retry.contains("requestAnimationFrame"))
    }

    @Test func changeAnimationAsksForTheChange() async throws {
        AnimationStub.reset(pages: [Self.goodPage, Self.goodPage])
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint
        let made = try await callToolForObject(s, "make_animation", ["request": "a dot", "start": 1, "end": 2.5])
        let id = try #require(made["id"] as? String)
        #expect(await refusal(s, "change_animation", ["id": id])?.contains("Say what to change") == true)
        let changed = try await callToolForObject(s, "change_animation", ["id": id, "change": "slower", "placement": "full screen"])
        #expect(changed["id"] as? String == id)
        #expect(AnimationStub.userText(AnimationStub.requests[1]).contains("slower"))
        let item = try #require(UUID(uuidString: id).flatMap { s.video.item(ItemID($0))?.item })
        #expect(item.animation?.placement == .fullScreen)
    }

    @Test func sideBySideIsMadeForHalfTheFrameAndMovesToAHeadshot() async throws {
        let half = Self.goodPage.replacingOccurrences(of: "width:1920px", with: "width:960px")
            .replacingOccurrences(of: "1500px", with: "700px")
        AnimationStub.reset(pages: [half, Self.goodPage])
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint

        let made = try await callToolForObject(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "placement": "speaker left"])
        let id = try #require((made["id"] as? String).flatMap { UUID(uuidString: $0) }.map(ItemID.init))
        let item = try #require(s.video.item(id)?.item)
        #expect(item.animation?.placement == .speakerLeft)
        #expect(item.transform == Transform(x: 0.5, y: 0, scale: 0.5))
        guard case .media(let sourceID, _) = item.content, let source = s.project.source(sourceID) else { Issue.record("no source"); return }
        #expect(source.pixelWidth == 960 && source.pixelHeight == 1080)
        #expect(AnimationStub.requests.count == 1)          // the half-width page passed the checks
        #expect((AnimationStub.requests[0]["system"] as? String)?.contains("right half") == true)
        // Regression: the inspector offered camera layouts (shape, corner, ring) for animations.
        #expect(!s.canUseLayout(item))

        try await s.remakeAnimation(id, placement: .headshot)
        let moved = try #require(s.video.item(id)?.item)
        #expect(moved.transform == Transform(x: 0, y: 0, scale: 1))
        #expect((AnimationStub.requests[1]["system"] as? String)?.contains("bottom-right corner") == true)
    }

    @Test func aNewShortRefitsItsAnimationsStacked() async throws {
        let half = Self.goodPage.replacingOccurrences(of: "width:1920px", with: "width:960px")
            .replacingOccurrences(of: "1500px", with: "700px")
        let stacked = Self.goodPage.replacingOccurrences(of: "width:1920px;height:1080px", with: "width:1080px;height:960px")
            .replacingOccurrences(of: "1500px", with: "800px").replacingOccurrences(of: "top:500px", with: "top:400px")
        AnimationStub.reset(pages: [half, stacked])
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint

        _ = try await callToolForObject(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "placement": "speaker left"])
        let shortID = try #require(s.newShort(ranges: [TimeRange(0, 5)]))
        // The Short got a copy, made again for its frame in the background.
        func copy() -> Item? { s.project.video(shortID)?.layers.flatMap(\.items).first { $0.animation != nil } }
        for _ in 0..<200 where copy()?.animation?.placement != .speakerTop { try await Task.sleep(for: .milliseconds(100)) }
        let item = try #require(copy())
        #expect(item.animation?.placement == .speakerTop)
        #expect(item.transform == Transform(x: 0, y: 0.5, scale: 1))
        guard case .media(let sourceID, _) = item.content, let source = s.project.source(sourceID) else { Issue.record("no source"); return }
        #expect(source.pixelWidth == 1080 && source.pixelHeight == 960)
        let refit = try #require(AnimationStub.requests.last)
        #expect(AnimationStub.userText(refit).contains("vertical Short"))
        #expect(AnimationStub.userText(refit).contains("width:960px"))           // its own page, to rework
        #expect((refit["system"] as? String)?.contains("below the speaker") == true)
        // Making a Short again from a Short (same shape) doesn't remake anything.
        #expect(s.fitAnimations(in: shortID) == nil)
    }

    @Test func threeVersionsAreMadeAndSwitchedBetween() async throws {
        let pages = ["#2ECC40", "#FF0000", "#0000FF", "#FFFF00"].map { Self.goodPage.replacingOccurrences(of: "#2ECC40", with: $0) }
        AnimationStub.reset(pages: pages)
        URLProtocol.registerClass(AnimationStub.self)
        defer { URLProtocol.unregisterClass(AnimationStub.self) }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint
        #expect(await refusal(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "versions": 4])?.contains("1, 2 or 3") == true)

        let made = try await callToolForObject(s, "make_animation", ["request": "a dot", "start": 1, "end": 3, "versions": 3])
        #expect(made["versions"] as? Int == 3)
        let idText = try #require(made["id"] as? String)
        let id = try #require(UUID(uuidString: idText).map(ItemID.init))
        // Three requests, each told which version it is.
        let texts = AnimationStub.requests.map(AnimationStub.userText)
        #expect(texts.count == 3)
        for n in 1...3 { #expect(texts.contains { $0.contains("version \(n) of 3") }) }
        let info = try #require(s.video.item(id)?.item.animation)
        let versions = try #require(info.versions)
        #expect(versions.count == 3 && Set(versions.map(\.source)).count == 3)
        #expect(info.currentVersion == 0)
        for v in versions { #expect(s.project.source(v.source) != nil) }

        // Switch to the second (free: no request), shown in the overview; then undo.
        let switched = try await callToolForObject(s, "change_animation", ["id": idText, "version": 2])
        #expect(switched["version"] as? Int == 2)
        #expect(AnimationStub.requests.count == 3)
        var item = try #require(s.video.item(id)?.item)
        #expect(item.content == .media(versions[1].source, speechLocked: false))
        let overview = try await callToolForObject(s, "get_overview")
        let entries = (overview["layers"] as? [[String: Any]] ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] }
        let entry = entries.first { $0["id"] as? String == idText }?["animation"] as? [String: Any]
        #expect(entry?["versions"] as? Int == 3 && entry?["version"] as? Int == 2)
        #expect(await refusal(s, "change_animation", ["id": idText, "version": 4])?.contains("3 versions") == true)

        // A change applies to the version showing; the others stay.
        try await s.remakeAnimation(id, change: "bigger")
        item = try #require(s.video.item(id)?.item)
        let after = try #require(item.animation?.versions)
        #expect(after.count == 3 && after[0] == versions[0] && after[2] == versions[2] && after[1] != versions[1])
        #expect(item.animation?.currentVersion == 1)
    }

    @Test func stockPicturesAreFetchedForTheAIAndKeptForChanges() async throws {
        let page = Self.goodPage.replacingOccurrences(of: "<body>", with: #"<body><img src="stock/pixabay-7.png" style="position:absolute;left:0;top:0;width:400px;height:300px;object-fit:cover">"#)
        AnimationStub.reset(pages: [page, page])
        URLProtocol.registerClass(AnimationStub.self)
        URLProtocol.registerClass(PixabayPictureStub.self)
        UserDefaults.app.set("https://pixabay.stub/api/", forKey: "PixabayImagesURL")
        defer {
            URLProtocol.unregisterClass(AnimationStub.self)
            URLProtocol.unregisterClass(PixabayPictureStub.self)
            UserDefaults.app.removeObject(forKey: "PixabayImagesURL")
        }
        let s = try savedSession(SampleProject.make().project)
        defer { removeProject(s) }
        s.animationEndpoint = Self.endpoint

        let made = try await callToolForObject(s, "make_animation", ["request": "Prague", "start": 1, "end": 3, "stock": "prague castle"])
        let id = try #require((made["id"] as? String).flatMap { UUID(uuidString: $0) }.map(ItemID.init))
        let package = try #require(s.packageURL)
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "animations/stock/pixabay-7.png").path))
        #expect(PixabayPictureStub.searched == ["prague castle"])
        let info = try #require(s.video.item(id)?.item.animation)
        #expect(info.stock?.map(\.path) == ["stock/pixabay-7.png"])
        #expect(AnimationStub.userText(AnimationStub.requests[0]).contains("stock/pixabay-7.png: castle, prague"))
        // A change sends the same pictures (no new search).
        try await s.remakeAnimation(id, change: "bigger photo")
        #expect(AnimationStub.userText(AnimationStub.requests[1]).contains("stock/pixabay-7.png"))
        #expect(PixabayPictureStub.searched.count == 1)
        #expect(s.video.item(id)?.item.animation?.stock == info.stock)
    }

    @Test func theEstimateFollowsTheAnimationModel() {
        let s = sampleSession()
        let estimate = s.animationCostEstimate()
        #expect(estimate?.hasPrefix("about $") == true)
    }
}

/// A stand-in for Claude's Messages API that answers each animation request with the next page.
nonisolated final class AnimationStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [[String: Any]] = []
    nonisolated(unsafe) static var pages: [String] = []
    /// Answers given as they are (a plan, a style) before any page.
    nonisolated(unsafe) static var answers: [String] = []

    static func reset(pages: [String], answers: [String] = []) { requests = []; self.pages = pages; self.answers = answers }

    static func userText(_ body: [String: Any]) -> String {
        ((body["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "animation.stub" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.requests.append(body)
        let text: String
        if !Self.answers.isEmpty {
            text = Self.answers.removeFirst()
        } else {
            let page = Self.pages.isEmpty ? "" : Self.pages.removeFirst()
            text = String(data: try! JSONSerialization.data(withJSONObject: ["name": "Green dot", "html": page]), encoding: .utf8)!
        }
        let answer: [String: Any] = ["content": [["type": "text", "text": text]], "stop_reason": "end_turn",
                                     "usage": ["input_tokens": 3000, "output_tokens": 9000]]
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A stand-in for Pixabay's picture search: one hit, whose picture is a small PNG.
nonisolated final class PixabayPictureStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var searched: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "pixabay.stub" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let data: Data
        if url.path.hasPrefix("/img/") {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0)!
            data = rep.representation(using: .png, properties: [:])!
        } else {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
            Self.searched.append(q)
            data = Data(#"{"hits":[{"id":7,"tags":"castle, prague","largeImageURL":"https://pixabay.stub/img/7.png","imageWidth":1920,"imageHeight":1280}]}"#.utf8)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
