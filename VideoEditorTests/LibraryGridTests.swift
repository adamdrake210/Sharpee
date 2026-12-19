import Foundation
import EditorCore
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
        let (shown, more) = MediaGridFilter.shown(clips(), search: "", showAll: false)
        #expect(shown.count == 10)
        #expect(more == 15)
        #expect(shown.first?.name == "Clip 25 street")
        #expect(shown.last?.name == "Clip 16 street")
    }

    @Test func showAllShowsEverything() {
        let (shown, more) = MediaGridFilter.shown(clips(), search: "", showAll: true)
        #expect(shown.count == 25)
        #expect(more == 0)
    }

    @Test func searchFindsOlderClipsToo() {
        let (shown, more) = MediaGridFilter.shown(clips(), search: "clip 02", showAll: false)
        #expect(shown.map(\.name) == ["Clip 02 street"])           // not among the newest ten
        #expect(more == 0)
        // Case doesn't matter, and the sidebar's search narrows it further.
        let kitchens = MediaGridFilter.shown(clips(), search: "KITCHEN", showAll: false)
        #expect(kitchens.entries.count == 8)
        #expect(kitchens.entries.allSatisfy { $0.name.hasSuffix("kitchen") })
        let both = MediaGridFilter.shown(clips(), search: "kitchen", sidebarSearch: "Clip 1", showAll: false)
        #expect(both.entries.map(\.name) == ["Clip 18 kitchen", "Clip 15 kitchen", "Clip 12 kitchen"])
    }

    @Test func aFewClipsShowWithoutShowAll() {
        let (shown, more) = MediaGridFilter.shown(clips(4), search: "", showAll: false)
        #expect(shown.count == 4)
        #expect(more == 0)
    }

    /// Files added at the same moment (copied in together) are in name order.
    @Test func sameTimeGoesByName() {
        let same = Date(timeIntervalSince1970: 0)
        let entries = ["b", "a", "c"].map { MediaLibrary.Entry(url: URL(fileURLWithPath: "/lib/\($0).mp4"), kind: .video, added: same) }
        #expect(MediaGridFilter.shown(entries, search: "", showAll: false).entries.map(\.name) == ["a", "b", "c"])
    }

    /// Regression (2026-12-18): right-clicking "Death Study" ▸ Insert into Timeline inserted
    /// "reading", every time. Each tile had its own menu, but the grid is one row of the
    /// sidebar's List, which showed one tile's menu for all of them. Now the grid has one menu,
    /// for the tile under the pointer.
    @Test func rightClickIsForTheTileUnderThePointer() {
        let entries = clips(12)
        let death = entries[4]
        #expect(MediaGridFilter.menuTarget(hovered: death.url, in: entries) == death)
        #expect(MediaGridFilter.menuTarget(hovered: entries[0].url, in: entries) == entries[0])
        #expect(MediaGridFilter.menuTarget(hovered: nil, in: entries) == nil)               // not over a tile: no menu
        #expect(MediaGridFilter.menuTarget(hovered: URL(fileURLWithPath: "/elsewhere.mp4"), in: entries) == nil)
    }

    // MARK: The project's media (2026-12-19, Adam: "it's a big, long list… a lot of scrolling")

    private func source(_ name: String, _ kind: SourceKind) -> SourceMedia {
        SourceMedia(name: name, location: .referenced(path: "/m/\(name)", bookmark: nil), kind: kind,
                    duration: 75, fps: 30, pixelWidth: 3840, pixelHeight: 2160)
    }

    @Test func theProjectGridShowsPicturesNotSounds() {
        let sources = [source("Take 1.mov", .camera), source("music.m4a", .audio), .blank(),
                       source("Take 1 screen.mov", .screen), source("logo.png", .image)]
        #expect(ProjectMediaGrid.shownSources(sources).map(\.name) == ["Take 1.mov", "Take 1 screen.mov", "logo.png"])
    }

    /// The newest import (the last in the project's list) comes first, like the library.
    @Test func theProjectGridShowsTheNewestFirst() {
        let tiles = (1...14).map { i in
            ProjectMediaGrid.tile(for: source("Take \(i).mov", .camera), order: i - 1,
                                  url: URL(fileURLWithPath: "/m/Take \(i).mov"), thumbnail: nil)
        }
        let (shown, more) = MediaGridFilter.shown(tiles, search: "", showAll: false)
        #expect(shown.first?.name == "Take 14")
        #expect(shown.count == 10)
        #expect(more == 4)
        #expect(MediaGridFilter.shown(tiles, search: "take 2", showAll: false).entries.map(\.name) == ["Take 2"])
    }

    @Test func aProjectTileShowsLengthPreviewAndMissingFiles() {
        var video = source("Take 3.mov", .camera)
        video.proxy = .building(progress: 0.4)
        let tile = ProjectMediaGrid.tile(for: video, order: 0, url: URL(fileURLWithPath: "/m/Take 3.mov"), thumbnail: nil)
        #expect(tile.corner == "1:15")
        #expect(tile.progress == 0.4)
        #expect(tile.isVideo && tile.playable)
        #expect(ProjectMediaGrid.status(of: video) == "4K · preview 40%")
        // A file whose drive isn't plugged in: no preview, and the help says why.
        let missing = ProjectMediaGrid.tile(for: video, order: 0, url: nil, thumbnail: nil)
        #expect(!missing.playable)
        #expect(missing.help.contains("drive"))
        let image = ProjectMediaGrid.tile(for: source("logo.png", .image), order: 0, url: URL(fileURLWithPath: "/m/logo.png"), thumbnail: nil)
        #expect(!image.isVideo && image.corner == nil)
    }

    // MARK: The other sections as grids (2026-12-19, Adam: "grid layout is much better, can we
    // do it for Takes, Sounds and music, Combos, Title styles, Caption styles and layouts…")

    private func take(_ n: Int, _ mode: Recorder.Mode = .camera) -> Take {
        Take(name: "Take \(n)", title: "Take \(n)", mode: mode, files: [URL(fileURLWithPath: "/r/Take \(n) camera.mov")],
             computerSound: nil, date: Date(timeIntervalSince1970: Double(n) * 3600))
    }

    @Test func takesShowNewestFirstAndSayWhereTheyreUsed() {
        let tiles = (1...12).map {
            TakesGrid.tile(for: take($0), usedIn: $0 == 12 ? ["Duolingo"] : [], here: $0 == 12, thumbnail: nil, length: 33)
        }
        let (shown, more) = MediaGridFilter.shown(tiles, search: "", showAll: false)
        #expect(shown.map(\.name).prefix(2) == ["Take 12", "Take 11"])
        #expect(more == 2)
        #expect(shown[0].badge == nil)                         // in the open video: no badge
        #expect(shown[1].badge == "Not used" && shown[1].warning)
        #expect(shown[0].corner == "0:33")
        let elsewhere = TakesGrid.tile(for: take(3), usedIn: ["Short 1"], here: false, thumbnail: nil, length: nil)
        #expect(elsewhere.badge == "In Short 1" && !elsewhere.warning)
        #expect(elsewhere.help.contains("Not in this video"))
    }

    /// A voice take and a library sound are sounds: they don't play on hover, a click plays them.
    @Test func soundsAreTilesThatPlayWhenClicked() {
        let voice = TakesGrid.tile(for: take(1, .voice), usedIn: [], here: false, thumbnail: nil, length: 5)
        #expect(voice.isSound && !voice.isVideo && voice.playable)
        let music = MediaLibrary.Entry(url: URL(fileURLWithPath: "/lib/Nitro Thrills.mp3"), kind: .audio)
        let tile = LibraryMediaGrid.tile(music, thumbnail: nil, details: "0:36")
        #expect(tile.isSound && tile.corner == "0:36" && tile.symbol == "music.note")
        #expect(tile.help.contains("Click to listen"))
    }

    /// Styles are told apart by name: right-click finds the one under the pointer.
    @Test func aStyleTileIsFoundByName() {
        let styles = CameraLayoutLibrary.all.map { Named($0) }
        guard let second = styles.dropFirst().first else { return }
        #expect(MediaGridFilter.menuTarget(hovered: second.id, in: styles)?.name == second.name)
        #expect(MediaGridFilter.menuTarget(hovered: nil, in: styles) == nil)
    }
}
