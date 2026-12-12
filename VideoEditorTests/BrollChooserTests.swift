import AppKit
import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Coverr as a second B-roll source, and Claude choosing the clip from stills (add_broll).
@MainActor @Suite(.serialized) struct BrollChooserTests {
    static let coverrJSON = """
    {"page": 0, "pages": 1, "page_size": 20, "total": 3, "hits": [
      {"id": "S1YbPl1NfI", "title": "Woman scrolling on her phone", "slug": "woman-scrolling", "description": "", "tags": ["phone", "social media"],
       "poster": "https://storage.coverr.co/p/a.jpg", "thumbnail": "https://storage.coverr.co/t/a.jpg",
       "is_vertical": false, "is_ai_generated": false, "aspect_ratio": "16:9", "duration": "11.625",
       "max_width": 2048, "max_height": 1152,
       "urls": {"mp4": "https://storage.coverr.co/v/a.mp4?token=1", "mp4_preview": "https://storage.coverr.co/v/a-p.mp4?token=1",
                "mp4_download": "https://storage.coverr.co/v/a.mp4?download=1"}},
      {"id": "AiMade", "title": "Neon city", "tags": [], "thumbnail": "https://storage.coverr.co/t/b.jpg",
       "is_ai_generated": true, "duration": 8, "max_width": 1920, "max_height": 1080,
       "urls": {"mp4": "https://storage.coverr.co/v/b.mp4"}},
      {"id": "NoUrls", "title": "Forest", "duration": 8, "max_width": 1920, "max_height": 1080}
    ]}
    """

    @Test func readsCoverrClips() throws {
        let results = try CoverrSearch.results(from: Data(Self.coverrJSON.utf8))
        #expect(results.map(\.id) == ["coverr-S1YbPl1NfI"])       // AI-made and address-less ones left out
        let clip = try #require(results.first)
        #expect(clip.source == .coverr && clip.sourceID == "S1YbPl1NfI")
        #expect(clip.duration == 11.625 && !clip.isPortrait)
        #expect(clip.credit.title == "Woman scrolling on her phone")
        #expect(clip.credit.license == "coverr" && !clip.credit.needsCredit)
        #expect(clip.credit.pageURL == "https://coverr.co/videos/woman-scrolling")
        #expect(clip.bestFile()?.url.absoluteString == "https://storage.coverr.co/v/a.mp4?token=1")
        #expect(clip.thumbnailURL?.lastPathComponent == "a.jpg")
        #expect(clip.previewURL?.lastPathComponent == "a-p.mp4")
    }

    @Test func eachSourcesBestClipsComeFirst() {
        func r(_ id: String) -> BrollSearch.Result { clip(id) }
        let mixed = BrollSearch.mix([[r("p1"), r("p2"), r("p3")], [r("c1")]])
        #expect(mixed.map(\.id) == ["p1", "c1", "p2", "p3"])
    }

    @Test func candidatesAreLongEnoughInTheFramesShape() {
        let clips = [clip("short", seconds: 2), clip("upright", seconds: 20, portrait: true), clip("a", seconds: 10), clip("b", seconds: 12)]
        #expect(BrollChooser.candidates(clips, seconds: 5, portrait: false).map(\.id) == ["a", "b"])
        #expect(BrollChooser.candidates(clips, seconds: 30, portrait: false).map(\.id) == ["short", "a", "b"])  // none long enough
        #expect(BrollChooser.candidates(clips, seconds: 5, portrait: false, limit: 1).map(\.id) == ["a"])
    }

    @Test func stillsAreShrunkForSending() throws {
        let big = try Self.png(width: 1280, height: 720)
        let small = try #require(BrollChooser.shrink(big))
        let image = try #require(NSBitmapImageRep(data: small))
        #expect(image.pixelsWide == 384 && image.pixelsHigh == 216)
    }

    @Test func theRequestShowsEveryStillWithWhatsSaid() throws {
        let still = Data([1, 2, 3])
        let body = BrollChooser.body([.init(still: still, about: "Phone (Pixabay, 9 s)"), .init(still: still, about: "Bird (Coverr, 6 s)")],
                                     shot: "phone scrolling", said: "everyone's on social media", portrait: false)
        let content = try #require(((body["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]])
        #expect(content.filter { $0["type"] as? String == "image" }.count == 2)
        let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        #expect(text.contains("everyone's on social media") && text.contains("phone scrolling"))
        #expect(text.contains("Clip 2: Bird (Coverr, 6 s)"))
    }

    @Test func readsTheChoiceAndTreatsZeroAsNone() throws {
        let choice = try BrollChooser.parse(Self.reply(clip: 2, reason: "Shows a phone"), count: 3)
        #expect(choice.index == 2 && choice.reason == "Shows a phone" && choice.cost > 0)
        #expect(try BrollChooser.parse(Self.reply(clip: 0, reason: "None fit"), count: 3).index == nil)
        #expect(try BrollChooser.parse(Self.reply(clip: 9, reason: ""), count: 3).index == nil)
    }

    /// add_broll from start to the refusal: both sources searched, the stills shown to Claude
    /// with the words spoken there, and "none fit" refused before anything is downloaded.
    @Test func brollIsRefusedWhenClaudeSaysNoneFit() async throws {
        let defaults = UserDefaults.app
        defaults.set("https://stub.test/pixabay/", forKey: "PixabayURL")
        defaults.set("https://stub.test/coverr", forKey: "CoverrURL")
        defaults.set("https://stub.test/claude", forKey: "AssistantURL")
        defer { ["PixabayURL", "CoverrURL", "AssistantURL"].forEach(defaults.removeObject) }
        StubServer.answers = [
            "/pixabay": Data(BrollSearchTests.json.utf8),
            "/coverr/videos": Data(Self.coverrJSON.utf8),
            "/claude": Self.reply(clip: 0, reason: "None of them shows a phone"),
            ".jpg": try Self.png(width: 640, height: 360),
        ]
        StubServer.requests = []
        URLProtocol.registerClass(StubServer.self)
        defer { URLProtocol.unregisterClass(StubServer.self) }

        let session = sampleSession()
        let before = session.video
        let refusal = try #require(await refusal(session, "add_broll", ["query": "phone scrolling", "start": 1.0, "end": 4.0]))
        #expect(refusal.contains("None of the 2 clips for \"phone scrolling\" didn't fit") && refusal.contains("None of them shows a phone"), "\(refusal) \(StubServer.requests.map(\.path))")
        #expect(session.video == before)
        let paths = StubServer.requests.map(\.path)
        #expect(paths.contains("/pixabay") && paths.contains("/coverr/videos") && paths.contains("/claude"))
        #expect(!paths.contains { $0.hasSuffix(".mp4") })            // nothing downloaded
        let sent = try #require(StubServer.requests.first { $0.path == "/claude" }?.body)
        #expect(String(decoding: sent, as: UTF8.self).contains("phone scrolling"))
    }

    // MARK: Helpers

    func clip(_ id: String, seconds: Double = 10, portrait: Bool = false) -> BrollSearch.Result {
        BrollSearch.Result(id: id, duration: seconds, thumbnailURL: URL(string: "https://x/\(id).jpg"), previewURL: nil,
                           files: [.init(url: URL(string: "https://x/\(id).mp4")!, width: portrait ? 1080 : 1920, height: portrait ? 1920 : 1080)],
                           credit: ImageCredit(title: id, creator: nil, license: "pixabay", licenseVersion: nil,
                                               licenseURL: nil, pageURL: nil, provider: nil))
    }

    /// A Messages API reply whose text is the chooser's JSON.
    static func reply(clip: Int, reason: String) -> Data {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: ["clip": clip, "reason": reason]), as: UTF8.self)
        return try! JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": text]], "stop_reason": "end_turn",
            "usage": ["input_tokens": 2000, "output_tokens": 50],
        ])
    }

    static func png(width: Int, height: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}

/// Answers requests to https://stub.test/… (and the sample stills) from `answers` (matched by path suffix) and
/// records what was asked.
nonisolated final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: Data] = [:]
    nonisolated(unsafe) static var requests: [(path: String, body: Data?)] = []

    /// The stand-in host, plus the sample answers' still and video hosts.
    override class func canInit(with request: URLRequest) -> Bool {
        ["stub.test", "cdn.pixabay.com", "storage.coverr.co"].contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        // URLSession turns a body into a stream before it reaches a URLProtocol.
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
            body = data
        }
        Self.requests.append((url.path, body))
        let answer = Self.answers.first { url.path.hasSuffix($0.key) }?.value
        let response = HTTPURLResponse(url: url, statusCode: answer == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
