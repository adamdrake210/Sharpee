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
