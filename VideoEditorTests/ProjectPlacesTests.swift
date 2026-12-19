import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// Projects move whole between this Mac and the external drive, and the home screen says where
/// each one is. (The user records on the Mac, often away from the drive, and moves a project to the
/// drive once it's edited.)
@MainActor
@Suite(.serialized)
struct ProjectPlacesTests {
    /// A pretend drive (its folder's disk "plugged in") in the tests' temporary folder.
    private func pretendDrive() throws -> URL {
        let drive = UserDefaults.testFolder.appending(path: "Drive \(UUID())/Sharpee Projects")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        UserDefaults.app.set(drive.path, forKey: ProjectPlaces.driveFolderKey)
        return drive
    }

    /// A project with a recording (a few bytes) in `folder`.
    private func project(named name: String, in folder: URL) throws -> URL {
        let package = folder.appending(path: name + "." + ProjectStore.fileExtension)
        try ProjectStore.save(Project.empty(name: name), to: package)
        let recordings = package.appending(path: "recordings")
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 300_000).write(to: recordings.appending(path: "Take 1.mov"))
        return package
    }

    @Test func eachProjectKnowsWhereItIs() throws {
        let drive = try pretendDrive()
        defer { UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey) }
        #expect(ProjectPlaces.place(of: ProjectPlaces.computerFolder.appending(path: "A.vedproj")) == .computer)
        #expect(ProjectPlaces.place(of: drive.appending(path: "B.vedproj")) == .drive)
        #expect(ProjectPlaces.place(of: URL(fileURLWithPath: "/somewhere/C.vedproj")) == .elsewhere)
        #expect(ProjectPlaces.driveConnected)
        UserDefaults.app.set("/Volumes/Not Plugged In \(UUID())/Sharpee Projects", forKey: ProjectPlaces.driveFolderKey)
        #expect(!ProjectPlaces.driveConnected)
    }

    @Test func aProjectMovesWholeAndTheOriginalGoes() async throws {
        let drive = try pretendDrive()
        defer { UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey) }
        let package = try project(named: "Moving \(UUID())", in: ProjectPlaces.computerFolder)
        let steps = Steps()
        let moved = try await ProjectMover.move(package, to: drive) { steps.add($0) }
        #expect(moved == drive.appending(path: package.lastPathComponent))
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(try ProjectStore.load(from: moved).name == package.deletingPathExtension().lastPathComponent)
        #expect(MediaLibrary.fileSize(moved.appending(path: "recordings/Take 1.mov")) == 300_000)
        #expect(steps.last == 1)
        // No half copy is left under the temporary name.
        #expect(!FileManager.default.fileExists(atPath: drive.appending(path: package.deletingPathExtension().lastPathComponent + ".moving").path))
    }

    @Test func aProjectDoesntReplaceOneAlreadyThere() async throws {
        let drive = try pretendDrive()
        defer { UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey) }
        let name = "Twice \(UUID())"
        let package = try project(named: name, in: ProjectPlaces.computerFolder)
        _ = try project(named: name, in: drive)
        await #expect(throws: ProjectMover.Failure.self) { try await ProjectMover.move(package, to: drive) }
        #expect(FileManager.default.fileExists(atPath: package.path))       // nothing lost
    }

    @Test func movingToTheComputerBringsInFilesUsedFromTheDrive() async throws {
        let package = try project(named: "Uses drive \(UUID())", in: ProjectPlaces.computerFolder)
        let footage = UserDefaults.testFolder.appending(path: "Camera Footage \(UUID()).mov")
        try Data(repeating: 1, count: 1000).write(to: footage)
        var project = try ProjectStore.load(from: package)
        let source = SourceMedia(name: "Clip", location: .referenced(path: footage.path, bookmark: nil),
                                 kind: .camera, duration: 3, fps: 30, pixelWidth: 1920, pixelHeight: 1080)
        project.sources.append(source)
        try ProjectStore.save(project, to: package)
        // (The pretend footage is "on the drive".)
        let copied = try await ProjectMover.bringInDriveFiles(package, isOnDrive: { $0.path == footage.path })
        #expect(copied == 1)
        let after = try ProjectStore.load(from: package)
        #expect(after.source(source.id)?.location == .collected(relativePath: "media/" + footage.lastPathComponent))
        #expect(MediaLibrary.fileSize(package.appending(path: "media/" + footage.lastPathComponent)) == 1000)
    }

    @Test func theAppMovesAProjectAndTheListSaysWhereItIs() async throws {
        let drive = try pretendDrive()
        defer { UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey) }
        let app = AppState()
        let package = try project(named: "Finished \(UUID())", in: ProjectPlaces.computerFolder)
        app.moveProject(at: package, to: .drive)
        #expect(app.moving?.to == .drive)
        for _ in 0..<100 where app.moving != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.moving == nil)
        #expect(app.moveError == nil)
        let moved = drive.appending(path: package.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: moved.path))

        let index = ProjectIndex()
        index.refresh()
        for _ in 0..<100 where index.loading { try await Task.sleep(for: .milliseconds(50)) }
        let listed = try #require(index.projects.first { $0.url.lastPathComponent == moved.lastPathComponent && !$0.offline })
        #expect(listed.place == .drive)
        #expect((listed.size ?? 0) >= 300_000)
        #expect(ProjectPlaces.knownDriveProjects.contains { $0.hasSuffix(moved.lastPathComponent) })

        // Drive unplugged: still listed, offline.
        UserDefaults.app.set(drive.path.replacingOccurrences(of: "Drive ", with: "Gone "), forKey: ProjectPlaces.driveFolderKey)
        ProjectPlaces.knownDriveProjects = [moved.path.replacingOccurrences(of: "Drive ", with: "Gone ")]
        index.refresh()
        for _ in 0..<100 where index.loading { try await Task.sleep(for: .milliseconds(50)) }
        let offline = try #require(index.projects.first { $0.name == listed.name && $0.offline })
        #expect(offline.offline)
        #expect(offline.place == .drive)
    }

    @Test func movingToAnUnpluggedDriveSaysSo() throws {
        let app = AppState()
        UserDefaults.app.set("/Volumes/Not Plugged In/Sharpee Projects", forKey: ProjectPlaces.driveFolderKey)
        defer { UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey) }
        app.moveProject(at: ProjectPlaces.computerFolder.appending(path: "Any.vedproj"), to: .drive)
        #expect(app.moveError == "\"Not Plugged In\" isn't plugged in.")
        #expect(app.moving == nil)
        UserDefaults.app.removeObject(forKey: ProjectPlaces.driveFolderKey)
        app.moveError = nil
        app.moveProject(at: ProjectPlaces.computerFolder.appending(path: "Any.vedproj"), to: .drive)
        #expect(app.moveError?.contains("Choose the projects folder on your drive first") == true)
    }
}

/// Progress values, collected from the copying thread.
private nonisolated final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.withLock { values.append(v) } }
    var last: Double? { lock.withLock { values.last } }
}
