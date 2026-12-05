import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// B-roll search (Pexels): reading its answer, naming clips and picking the size to download.
@MainActor @Suite struct BrollSearchTests {
    static let json = """
    {"page": 1, "per_page": 24, "videos": [
      {"id": 855029, "url": "https://www.pexels.com/video/a-baby-crying-in-bed-855029/",
       "image": "https://images.pexels.com/videos/855029/pictures/preview-0.jpg", "duration": 12,
       "user": {"id": 1, "name": "Jane Doe", "url": "https://www.pexels.com/@jane"},
       "video_files": [
         {"id": 1, "quality": "uhd", "file_type": "video/mp4", "width": 3840, "height": 2160, "fps": 25, "link": "https://videos.pexels.com/4k.mp4"},
         {"id": 2, "quality": "hd", "file_type": "video/mp4", "width": 1920, "height": 1080, "fps": 25, "link": "https://videos.pexels.com/1080.mp4"},
         {"id": 3, "quality": "sd", "file_type": "video/mp4", "width": 640, "height": 360, "fps": 25, "link": "https://videos.pexels.com/360.mp4"}],
       "video_pictures": []},
      {"id": 2, "url": "https://www.pexels.com/video/2/", "image": null, "duration": 5, "user": null,
       "video_files": [{"id": 9, "quality": "sd", "file_type": "video/quicktime", "width": 640, "height": 360, "link": "https://x/y.mov"}]}
    ]}
    """

    @Test func readsClipsAndPicksTheSizeToDownload() throws {
        let results = try BrollSearch.results(from: Data(Self.json.utf8))
        #expect(results.map(\.id) == [855029])          // the second has no MP4 version
        let clip = try #require(results.first)
        #expect(clip.duration == 12)
        #expect(clip.credit.title == "A baby crying in bed")
        #expect(clip.credit.creator == "Jane Doe" && clip.credit.license == "pexels" && !clip.credit.needsCredit)
        #expect(clip.bestFile()?.url.lastPathComponent == "1080.mp4")     // enough for 1080p, not the 4K one
        #expect(clip.previewURL?.lastPathComponent == "360.mp4")          // the smallest, for hovering
    }

    @Test func titlesFromPageAddresses() {
        #expect(BrollSearch.title(fromPage: "https://www.pexels.com/video/prague-tram-at-night-123/") == "Prague tram at night")
        #expect(BrollSearch.title(fromPage: "https://www.pexels.com/video/2/") == "Pexels video")
        #expect(BrollSearch.title(fromPage: nil) == "Pexels video")
    }

    @Test func aClipNeverPlaysLongerThanItself() {
        let session = sampleSession()
        #expect(session.brollLength(at: 1, clipSeconds: 1.5) == 1.5)
        #expect(session.brollLength(at: 1, clipSeconds: 60) <= 15)
    }

    @Test func aSmallClipIsDownloadedAtItsBiggestSize() {
        let small = BrollSearch.Result(id: 1, duration: 3, thumbnailURL: nil, previewURL: nil,
                                       files: [.init(url: URL(string: "https://x/a.mp4")!, width: 960, height: 540),
                                               .init(url: URL(string: "https://x/b.mp4")!, width: 1280, height: 720)],
                                       credit: ImageCredit(title: "", creator: nil, license: "pexels", licenseVersion: nil,
                                                           licenseURL: nil, pageURL: nil, provider: nil))
        #expect(small.bestFile()?.url.lastPathComponent == "b.mp4")
    }
}
