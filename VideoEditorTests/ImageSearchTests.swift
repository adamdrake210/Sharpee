import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Image search (OVL-007–011): reading Openverse's answer, file names and how long an image lasts.
@MainActor @Suite struct ImageSearchTests {
    /// Openverse's JSON, cut down: one usable result, one non-commercial one, one without a URL.
    static let json = """
    {"result_count": 3, "results": [
      {"id": "a", "title": "Devil's Bridge", "url": "https://live.staticflickr.com/1/a_b.jpg",
       "thumbnail": "https://api.openverse.org/v1/images/a/thumb/", "creator": "Jane Doe",
       "license": "by", "license_version": "2.0", "license_url": "https://creativecommons.org/licenses/by/2.0/",
       "foreign_landing_url": "https://www.flickr.com/photos/x/1", "provider": "flickr", "width": 1024, "height": 683},
      {"id": "b", "title": "No selling", "url": "https://example.org/b.jpg", "license": "by-nc", "license_version": "2.0"},
      {"id": "c", "title": "Broken", "url": "", "license": "cc0"}
    ]}
    """

    @Test func readsResultsAndDropsNonCommercialOnes() throws {
        let results = try ImageSearch.results(from: Data(Self.json.utf8))
        #expect(results.map(\.id) == ["a"])
        let credit = try #require(results.first?.credit)
        #expect(credit.creator == "Jane Doe" && credit.licenseName == "CC BY 2.0")
        #expect(credit.pageURL == "https://www.flickr.com/photos/x/1")
        #expect(results.first?.width == 1024)
    }

    @Test func fileNamesFromTitles() {
        #expect(EditorSession.fileName(for: "AC/DC: live") == "AC DC  live")
        #expect(EditorSession.fileName(for: "  ") == "Image")
        #expect(EditorSession.fileName(for: String(repeating: "x", count: 100)).count == 60)
    }

    @Test func aSearchedImageLastsAtLeastTwoAndAtMostFifteenSeconds() {
        let session = sampleSession()
        let length = session.searchedImageLength(at: 1)
        #expect(length >= 2 && length <= 15)
        #expect(session.searchedImageLength(at: session.duration + 100) <= 15)
    }
}
