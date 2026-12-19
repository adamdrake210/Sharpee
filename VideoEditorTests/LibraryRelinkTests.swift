import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Files that moved are found again in the library by name. Regression (2026-12-14): after the
/// library moved to an external drive, projects and combos still pointed at
/// ~/Movies/VideoEditor/Library, so the intro combo's video and music were "missing".
@MainActor
struct LibraryRelinkTests {
    /// A source that points at a file that isn't there (like the old library folder).
    private func movedSource(_ name: String) -> SourceMedia {
        SourceMedia(name: name, location: .referenced(path: "/nowhere/old library/\(name)", bookmark: nil),
                    kind: .audio, duration: 3, fps: 30, pixelWidth: 0, pixelHeight: 0)
    }

    /// Puts a small file in the library (in a subfolder if given) and returns it.
    private func libraryFile(_ name: String, in subfolder: String? = nil) throws -> URL {
        var folder = MediaLibrary.folder
        if let subfolder { folder = folder.appending(path: subfolder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data("sound".utf8).write(to: url)
        LibraryIndex.forget()
        return url
    }

    @Test func aMovedFileIsFoundInTheLibrary() throws {
        let name = "Intro music \(UUID()).mp3"
        let file = try libraryFile(name)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(MediaFiles.url(for: movedSource(name), package: nil)?.standardizedFileURL == file.standardizedFileURL)
    }

    @Test func aFileInALibrarySubfolderIsFoundToo() throws {
        let name = "Boom \(UUID()).mp3"
        let file = try libraryFile(name.uppercased(), in: "Sound Effects")
        defer { try? FileManager.default.removeItem(at: file) }
        // The name's case doesn't matter (APFS doesn't mind either).
        #expect(MediaFiles.url(for: movedSource(name), package: nil)?.standardizedFileURL == file.standardizedFileURL)
    }

    @Test func aFileThatIsNowhereIsStillMissing() {
        #expect(MediaFiles.url(for: movedSource("Not there \(UUID()).mp3"), package: nil) == nil)
    }

    /// Regression (2026-12-15): the library folder on the drive was deleted, and the overlay's
    /// bookmark followed it into the drive's Trash, which Sharpee can't open, so the overlay
    /// was "missing" though the library on the Mac has it.
    @Test func aBookmarkIntoTheTrashUsesTheLibraryCopy() throws {
        let name = "Like and Subscribe \(UUID()).mp4"
        let file = try libraryFile(name)
        defer { try? FileManager.default.removeItem(at: file) }
        // A file whose bookmark is made, then the file goes to the Trash.
        let gone = FileManager.default.temporaryDirectory.appending(path: name)
        try Data("old".utf8).write(to: gone)
        let bookmark = try gone.bookmarkData()
        var trashed: NSURL?
        try FileManager.default.trashItem(at: gone, resultingItemURL: &trashed)
        defer { if let trashed { try? FileManager.default.removeItem(at: trashed as URL) } }
        var stale = false
        let followed = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        try #require(MediaFiles.isInTrash(followed))                // the bookmark did follow it

        let source = SourceMedia(name: name, location: .referenced(path: gone.path, bookmark: bookmark),
                                 kind: .camera, duration: 5, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        #expect(MediaFiles.url(for: source, package: nil)?.standardizedFileURL == file.standardizedFileURL)
    }

    @Test func trashFoldersAreRecognised() {
        #expect(MediaFiles.isInTrash(URL(fileURLWithPath: "/Volumes/Projects Drive/.Trashes/501/Sharpee Library/a.mp4")))
        #expect(MediaFiles.isInTrash(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash/a.mp4")))
        #expect(!MediaFiles.isInTrash(URL(fileURLWithPath: "/Volumes/Projects Drive/Sharpee Library/a.mp4")))
    }

    /// The exact case that broke: the project already had the combo's files under their old
    /// path, and inserting the combo again reused the project's copy (same source id).
    @Test func reinsertingAComboWithAnOldPathStillPlays() throws {
        let name = "czech-learner-intro \(UUID()).mp3"
        let file = try libraryFile(name)
        defer { try? FileManager.default.removeItem(at: file) }
        let session = sampleSession()
        let old = movedSource(name)
        session.perform([.addSource(old)], label: "Add")
        let source = try #require(session.project.source(old.id))
        #expect(MediaFiles.url(for: source, package: session.packageURL) != nil)
    }
}
