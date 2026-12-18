import Foundation
import Testing
@testable import VideoEditor

/// The library's videos and images as a grid (2026-12-18, Adam: "it's going to end up being
/// loads of videos"): the newest 10 first, the rest found by searching or with Show all.
struct LibraryGridTests {
    /// "Clip 01" … "Clip 25", one a day, so Clip 25 is the newest; every third is a kitchen.
    private func clips(_ count: Int = 25) -> [MediaLibrary.Entry] {
        (1...count).map { i in
            let name = String(format: "Clip %02d %@", i, i % 3 == 0 ? "kitchen" : "street")
            return MediaLibrary.Entry(url: URL(fileURLWithPath: "/lib/\(name).mp4"), kind: .video,
                                      added: Date(timeIntervalSince1970: Double(i) * 86_400))
        }
    }

    @Test func theNewestTenShowFirst() {
        let (shown, more) = LibraryGridFilter.shown(clips(), search: "", showAll: false)
        #expect(shown.count == 10)
        #expect(more == 15)
        #expect(shown.first?.name == "Clip 25 street")
        #expect(shown.last?.name == "Clip 16 street")
    }

    @Test func showAllShowsEverything() {
        let (shown, more) = LibraryGridFilter.shown(clips(), search: "", showAll: true)
        #expect(shown.count == 25)
        #expect(more == 0)
    }

    @Test func searchFindsOlderClipsToo() {
        let (shown, more) = LibraryGridFilter.shown(clips(), search: "clip 02", showAll: false)
        #expect(shown.map(\.name) == ["Clip 02 street"])           // not among the newest ten
        #expect(more == 0)
        // Case doesn't matter, and the sidebar's search narrows it further.
        let kitchens = LibraryGridFilter.shown(clips(), search: "KITCHEN", showAll: false)
        #expect(kitchens.entries.count == 8)
        #expect(kitchens.entries.allSatisfy { $0.name.hasSuffix("kitchen") })
        let both = LibraryGridFilter.shown(clips(), search: "kitchen", sidebarSearch: "Clip 1", showAll: false)
        #expect(both.entries.map(\.name) == ["Clip 18 kitchen", "Clip 15 kitchen", "Clip 12 kitchen"])
    }

    @Test func aFewClipsShowWithoutShowAll() {
        let (shown, more) = LibraryGridFilter.shown(clips(4), search: "", showAll: false)
        #expect(shown.count == 4)
        #expect(more == 0)
    }

    /// Files added at the same moment (copied in together) are in name order.
    @Test func sameTimeGoesByName() {
        let same = Date(timeIntervalSince1970: 0)
        let entries = ["b", "a", "c"].map { MediaLibrary.Entry(url: URL(fileURLWithPath: "/lib/\($0).mp4"), kind: .video, added: same) }
        #expect(LibraryGridFilter.shown(entries, search: "", showAll: false).entries.map(\.name) == ["a", "b", "c"])
    }

    /// Regression (2026-12-18): right-clicking "Death Study" ▸ Insert into Timeline inserted
    /// "reading", every time. Each tile had its own menu, but the grid is one row of the
    /// sidebar's List, which showed one tile's menu for all of them. Now the grid has one menu,
    /// for the tile under the pointer.
    @Test func rightClickIsForTheTileUnderThePointer() {
        let entries = clips(12)
        let death = entries[4]
        #expect(LibraryMediaGrid.menuTarget(hovered: death.url, in: entries) == death)
        #expect(LibraryMediaGrid.menuTarget(hovered: entries[0].url, in: entries) == entries[0])
        #expect(LibraryMediaGrid.menuTarget(hovered: nil, in: entries) == nil)               // not over a tile: no menu
        #expect(LibraryMediaGrid.menuTarget(hovered: URL(fileURLWithPath: "/elsewhere.mp4"), in: entries) == nil)
    }
}
