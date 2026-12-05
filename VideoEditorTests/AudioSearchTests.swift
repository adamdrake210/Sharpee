import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Music and sound-effect search (Openverse): reading its answer and keeping only licences
/// that can be put to a monetised video.
@MainActor @Suite struct AudioSearchTests {
    static let json = """
    {"result_count": 4, "results": [
      {"id": "a1", "title": "Upbeat Corporate", "url": "https://prod-1.storage.jamendo.com/?trackid=1&format=mp32",
       "creator": "Soundrider", "license": "by", "license_version": "3.0",
       "license_url": "https://creativecommons.org/licenses/by/3.0/",
       "foreign_landing_url": "https://www.jamendo.com/track/1", "provider": "jamendo", "source": "jamendo",
       "duration": 100000, "genres": ["corporate", "indie"]},
      {"id": "a2", "title": "Deep Whoosh", "url": "https://cdn.freesound.org/previews/1/1-hq.mp3",
       "creator": "Sam", "license": "cc0", "license_version": "1.0", "provider": "freesound",
       "duration": 3155, "genres": null},
      {"id": "a3", "title": "Lullaby", "url": "https://x/3.mp3", "license": "by-nd", "duration": 1000},
      {"id": "a4", "title": "Rains", "url": "https://x/4.mp3", "license": "by-sa", "duration": 1000},
      {"id": "a5", "title": "Loop", "url": "https://x/5.mp3", "license": "by-nc", "duration": 1000}
    ]}
    """

    @Test func readsResultsAndDropsLicencesThatDontFitAVideo() throws {
        let results = try AudioSearch.results(from: Data(Self.json.utf8))
        // No-derivatives, share-alike and non-commercial files are left out.
        #expect(results.map(\.id) == ["a1", "a2"])
        let song = results[0]
        #expect(song.duration == 100)                  // Openverse gives milliseconds
        #expect(song.genres == ["corporate", "indie"])
        #expect(song.credit.needsCredit && song.credit.licenseName == "CC BY 3.0")
        #expect(song.credit.pageURL == "https://www.jamendo.com/track/1" && song.credit.provider == "jamendo")
        let sound = results[1]
        #expect(abs(sound.duration - 3.155) < 0.001 && sound.genres.isEmpty)
        #expect(!sound.credit.needsCredit)             // CC0: no credit needed
    }

    @Test func searchesTheRightCollection() {
        #expect(AudioSearch.Kind.music.source == "jamendo")
        #expect(AudioSearch.Kind.soundEffect.source == "freesound")
    }
}
