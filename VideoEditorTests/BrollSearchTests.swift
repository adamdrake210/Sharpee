import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// B-roll search (Pixabay): reading its answer, naming clips and picking the size to download.
@MainActor @Suite struct BrollSearchTests {
    static let json = """
    {"total": 2, "totalHits": 2, "hits": [
      {"id": 855029, "pageURL": "https://pixabay.com/videos/id-855029/", "type": "film",
       "tags": "baby, crying, child", "duration": 12, "user_id": 1, "user": "JaneDoe",
       "videos": {
         "large":  {"url": "https://cdn.pixabay.com/4k.mp4", "width": 3840, "height": 2160, "size": 1, "thumbnail": "https://cdn.pixabay.com/4k.jpg"},
         "medium": {"url": "https://cdn.pixabay.com/1080.mp4", "width": 1920, "height": 1080, "size": 1, "thumbnail": "https://cdn.pixabay.com/1080.jpg"},
         "small":  {"url": "https://cdn.pixabay.com/720.mp4", "width": 1280, "height": 720, "size": 1, "thumbnail": ""},
         "tiny":   {"url": "https://cdn.pixabay.com/540.mp4", "width": 960, "height": 540, "size": 1, "thumbnail": ""}}},
      {"id": 2, "pageURL": "https://pixabay.com/videos/id-2/", "tags": "", "duration": 5, "user": "Sam",
       "videos": {"large": {"url": "", "width": 0, "height": 0, "size": 0, "thumbnail": ""},
                  "tiny": {"url": "https://cdn.pixabay.com/up.mp4", "width": 540, "height": 960, "size": 1}}}
    ]}
    """

    /// add_broll has no one to choose a clip: the most relevant in the frame's shape that's long
    /// enough, else the longest in that shape, else whatever can be downloaded.
    @Test func theAIsClipIsTheFirstLongEnoughOneInTheFramesShape() throws {
        let results = try BrollSearch.results(from: Data(Self.json.utf8))      // 12 s wide, 5 s upright
        #expect(BrollSearch.pick(results, seconds: 4, portrait: false)?.id == "pixabay-855029")
        #expect(BrollSearch.pick(results, seconds: 20, portrait: false)?.id == "pixabay-855029")   // none long enough: the longest
        #expect(BrollSearch.pick(results, seconds: 4, portrait: true)?.id == "pixabay-2")
        #expect(BrollSearch.pick(results, seconds: 30, portrait: true)?.id == "pixabay-2")
        #expect(BrollSearch.pick([results[0]], seconds: 4, portrait: true)?.id == "pixabay-855029")  // only the other shape
        #expect(BrollSearch.pick([], seconds: 4, portrait: false) == nil)
    }

    @Test func readsClipsAndPicksTheSizeToDownload() throws {
        let results = try BrollSearch.results(from: Data(Self.json.utf8))
        #expect(results.map(\.id) == ["pixabay-855029", "pixabay-2"])
        #expect(results[0].source == .pixabay && results[0].sourceID == "855029")
        let clip = try #require(results.first)
        #expect(clip.duration == 12)
        #expect(clip.credit.title == "Baby, crying, child")
        #expect(clip.credit.creator == "JaneDoe" && clip.credit.license == "pixabay" && !clip.credit.needsCredit)
        #expect(clip.credit.pageURL == "https://pixabay.com/videos/id-855029/")
        #expect(clip.thumbnailURL?.lastPathComponent == "1080.jpg")
        #expect(clip.bestFile()?.url.lastPathComponent == "1080.mp4")     // enough for 1080p, not the 4K one
        #expect(clip.previewURL?.lastPathComponent == "540.mp4")          // the smallest, for hovering
        #expect(!clip.isPortrait)
        // The missing "large" size (empty address, 0 × 0) is skipped.
        let upright = results[1]
        #expect(upright.files.count == 1 && upright.isPortrait)
        #expect(upright.credit.title == "Pixabay video")
    }

    @Test func titlesFromTags() {
        #expect(BrollSearch.title(fromTags: "prague, tram, night") == "Prague, tram, night")
        #expect(BrollSearch.title(fromTags: "  ") == "Pixabay video")
        #expect(BrollSearch.title(fromTags: nil) == "Pixabay video")
    }

    @Test func aClipNeverPlaysLongerThanItself() {
        let session = sampleSession()
        #expect(session.brollLength(at: 1, clipSeconds: 1.5) == 1.5)
        #expect(session.brollLength(at: 1, clipSeconds: 60) <= 15)
    }

    @Test func aSmallClipIsDownloadedAtItsBiggestSize() {
        let small = BrollSearch.Result(id: "x", duration: 3, thumbnailURL: nil, previewURL: nil,
                                       files: [.init(url: URL(string: "https://x/a.mp4")!, width: 960, height: 540),
                                               .init(url: URL(string: "https://x/b.mp4")!, width: 1280, height: 720)],
                                       credit: ImageCredit(title: "", creator: nil, license: "pixabay", licenseVersion: nil,
                                                           licenseURL: nil, pageURL: nil, provider: nil))
        #expect(small.bestFile()?.url.lastPathComponent == "b.mp4")
    }
}
