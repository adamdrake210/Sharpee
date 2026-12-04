import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Opening another project used to drop the open one mid-export (only the agent's
/// open_project checked), and left its background jobs (e.g. whisper) running for nothing.
@MainActor
@Suite struct LeavingAProjectTests {
    /// Two empty projects in a temporary folder (deleted with `cleanUp`).
    func twoProjects() throws -> (folder: URL, a: URL, b: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SharpeeTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ name: String) throws -> URL {
            let url = folder.appending(path: "\(name).\(ProjectStore.fileExtension)")
            try ProjectStore.save(Project.empty(name: name), to: url)
            return url
        }
        return (folder, try make("A"), try make("B"))
    }

    @Test func anotherProjectDoesntOpenWhileExporting() throws {
        let (folder, a, b) = try twoProjects()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AppState()
        app.open(a)
        let first = app.session
        try #require(app.isOpen(a))

        first.exportJob.progress = 0.3                        // as if exporting
        app.open(b)                                       // File ▸ Open, or Home
        #expect(app.session === first)
        #expect(first.lastError?.contains("export") == true)
        first.lastError = nil
        app.openLink(try #require(ProjectLink.make(package: b)))   // a sharpee:// link
        #expect(app.session === first)
        #expect(first.lastError?.contains("export") == true)
        app.openSample()
        #expect(app.session === first)

        first.exportJob.progress = nil                        // the export finished
        app.open(b)
        #expect(app.isOpen(b))
        #expect(first.isClosed)
    }

    @Test func openingTheOpenProjectAgainKeepsItAsItIs() throws {
        let (folder, a, _) = try twoProjects()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AppState()
        app.open(a)
        let first = app.session
        app.showingHome = true
        app.open(a)
        #expect(app.session === first)                    // same session: undo history kept
        #expect(!app.showingHome)
    }

    @Test func closingStopsBackgroundJobs() {
        let session = EditorSession.sample()
        let job = session.startJob { try? await Task.sleep(for: .seconds(30)) }
        session.close()
        #expect(job.isCancelled)
        #expect(session.startJob { }.isCancelled)         // none start afterwards
    }
}
