import Foundation

// (`nonisolated`: settings are read from any thread. UserDefaults is thread-safe, though it
// isn't marked Sendable, hence the `unsafe`.)
nonisolated extension UserDefaults {
    /// The app's settings (and where its projects, library and skills live). Use this, not
    /// `UserDefaults.standard`, everywhere in the app (and `@AppStorage(..., store: .app)`).
    ///
    /// Normally it *is* `.standard`. While the unit tests run (VideoEditorTests), it's a
    /// separate, emptied-at-start set of settings whose projects, library and skills folders
    /// (and animation styles) are in a temporary folder, so tests never read or change the user's real settings, combos,
    /// skills, library or projects.
    nonisolated(unsafe) static let app: UserDefaults = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return .standard }
        let name = "Sharpee.tests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let folder = testFolder
        try? FileManager.default.removeItem(at: folder)
        for sub in ["Projects", "Library", "Skills"] {
            try? FileManager.default.createDirectory(at: folder.appending(path: sub), withIntermediateDirectories: true)
        }
        defaults.set(folder.appending(path: "Projects").path, forKey: "projectsFolder")
        defaults.set(folder.appending(path: "Library").path, forKey: "libraryFolder")
        defaults.set(folder.appending(path: "Skills").path, forKey: "SkillsFolder")
        // Not the user's own animation styles (made with just Clean the first time it's read).
        defaults.set(folder.appending(path: "Animation Styles").path, forKey: "AnimationStylesFolder")
        defaults.set(true, forKey: "EndCardComboMade")     // no End Card combo made from old settings
        defaults.set("en,cs", forKey: "SpokenLanguages")   // the tests' videos mix English and Czech
        return defaults
    }()

    /// Where the tests' projects, library and skills go (emptied each time the tests start).
    static var testFolder: URL { FileManager.default.temporaryDirectory.appending(path: "SharpeeTests") }
}
