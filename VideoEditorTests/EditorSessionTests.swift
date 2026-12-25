import Foundation
import Testing
import EditorCore
@testable import VideoEditor

/// The editor session: what's allowed when (export, renaming), saving, and settings that
/// change what an edit does.
@MainActor
@Suite struct EditorSessionTests {
    @Test func theTestsUseTheirOwnFolders() {
        #expect(AppState.projectsFolder.path.hasPrefix(UserDefaults.testFolder.path))
        #expect(MediaLibrary.folder.path.hasPrefix(UserDefaults.testFolder.path))
        #expect(SkillStore.folder.path.hasPrefix(UserDefaults.testFolder.path))
        #expect(UserDefaults.app !== UserDefaults.standard)
    }

    @Test func exportBlockersSayWhyNot() throws {
        #expect(sampleSession().exportBlocker == "Open or create a project to export.")

        let empty = try savedSession(Project.empty(name: "Empty"))
        defer { removeProject(empty) }
        #expect(empty.exportBlocker == "The video is empty.")

        let (sample, _) = SampleProject.make()
        let session = try savedSession(sample)
        defer { removeProject(session) }
        session.exportJob.progress = 0.5
        #expect(session.exportBlocker == "An export is already running.")
        #expect(session.busyWithFiles == "an export")
        session.exportJob.progress = nil
        session.cleaningVoice[session.project.sources[0].id] = 0.2
        #expect(session.exportBlocker?.contains("Voice Clean-up") == true)
        #expect(session.busyWithFiles == "Voice Clean-up")
    }

    @Test func editsAreSavedAndLogged() async throws {
        let (sample, _) = SampleProject.make()
        let session = try savedSession(sample)
        defer { removeProject(session) }
        let package = try #require(session.packageURL)
        session.perform(.addMarker(session.videoID, Marker(at: .absolute(2), note: "saved?")), label: "Add marker")

        #expect(await waitUntil { ((try? ProjectStore.load(from: package))?.videos[0].markers.count ?? 0) == 1 })
        let log = try String(contentsOf: package.appending(path: "log/operations.jsonl"), encoding: .utf8)
        #expect(log.contains("Add marker"))

        session.undo()                                   // undo is saved too
        #expect(await waitUntil { (try? ProjectStore.load(from: package))?.videos[0].markers.isEmpty == true })
        session.redo()
        #expect(session.video.markers.count == 1)
    }

    @Test func aNewShortIsTightenedOnlyWhenTheSettingIsOn() throws {
        func shortLength(tighten: Bool) throws -> Double {
            UserDefaults.app.set(tighten, forKey: "ShortsTightenPauses")
            defer { UserDefaults.app.removeObject(forKey: "ShortsTightenPauses") }
            let session = sampleSession()
            let id = try #require(session.newShort(ranges: [TimeRange(0, 30)], name: "S"))
            #expect(session.videoID == id && session.video.kind == .short)
            return session.duration
        }
        let loose = try shortLength(tighten: false)
        let tight = try shortLength(tighten: true)
        #expect(abs(loose - 30) < 0.05)                  // exactly the stretch
        #expect(tight < loose)
    }

    @Test func aShortNeedsASelection() {
        let session = sampleSession()
        session.newShortFromSelection()
        #expect(session.lastError?.contains("Select the words") == true)
        #expect(session.project.videos.count == 1)
    }
}

/// Renaming projects (Home ▸ Rename, or the title in the toolbar).
@MainActor
@Suite struct RenameProjectTests {
    @Test func renamingTheOpenProjectMovesItsFolderAndKeepsItOpen() throws {
        let app = AppState()
        let session = try savedSession(Project.empty(name: "Old"))
        defer { removeProject(session); removeProject(app.session) }
        app.open(try #require(session.packageURL))
        let opened = app.session
        let target = try app.renameProject(at: try #require(opened.packageURL), to: "New: name/with slashes")

        #expect(target.lastPathComponent == "New- name-with slashes.\(ProjectStore.fileExtension)")
        #expect(app.session === opened)                   // still open, with its undo history
        #expect(app.isOpen(target))
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(opened.project.name == "New- name-with slashes")
    }

    @Test func renamingIsRefusedOnAClashOrWhileBusy() throws {
        let app = AppState()
        let a = try savedSession(Project.empty(name: "Taken"))
        let b = try savedSession(Project.empty(name: "Other"))
        defer { removeProject(a); removeProject(b); removeProject(app.session) }
        let bURL = try #require(b.packageURL)
        // a's folder has a UUID in its name; rename it to a plain name first, then clash with it.
        let plain = try app.renameProject(at: try #require(a.packageURL), to: "Taken")
        #expect(throws: (any Error).self) { try app.renameProject(at: bURL, to: "Taken") }
        #expect(FileManager.default.fileExists(atPath: bURL.path))
        try? FileManager.default.removeItem(at: plain)

        app.open(bURL)
        app.session.exportJob.progress = 0.5
        #expect(throws: (any Error).self) { try app.renameProject(at: bURL, to: "Busy") }
        app.session.exportJob.progress = nil
    }
}

/// What the session works out once per edit (the resolved video, cut and gap list, video
/// lengths) has to be worked out again after every edit, and only then.
@MainActor
@Suite struct SessionCacheTests {
    @Test func cutsAndGapsFollowEdits() throws {
        let session = sampleSession()
        let before = session.timelineCutsAndGaps.cuts.count
        let kept = session.resolved.keptWords
        session.perform(.deleteWords(session.videoID, from: kept[3], through: kept[4]), label: "Delete")
        #expect(session.timelineCutsAndGaps.cuts.count == before + 1)
        session.editor.undo()
        #expect(session.timelineCutsAndGaps.cuts.count == before)
    }

    /// Right-click on an orange cut line in the timeline: Restore finds that cut (and only
    /// near the line), and puts the words back.
    @Test func theCutUnderARightClickCanBeRestored() throws {
        let session = sampleSession()
        let kept = session.resolved.keptWords
        let removed = [kept[3], kept[4]]
        let before = session.timelineCutsAndGaps.cuts      // the sample already has some cuts
        session.perform(.deleteWords(session.videoID, from: kept[3], through: kept[4]), label: "Delete")
        let line = try #require(session.timelineCutsAndGaps.cuts.first { t in !before.contains { abs($0 - t) < 0.001 } })
        let near = { (t: Double) in
            TimelineData.cutMarker(near: t, tolerance: 0.05, resolved: session.resolved, tokens: session.scriptTokens)
        }
        #expect(near(line + 1) == nil)
        let cut = try #require(near(line + 0.03))
        session.restore(cut)
        #expect(session.timelineCutsAndGaps.cuts.count == before.count)
        #expect(removed.allSatisfy { session.resolved.keptWords.contains($0) })
    }

    /// Double-click a word, empty the box: the word is cut (it used to stay, unchanged).
    @Test func emptyingAWordsCorrectionCutsIt() throws {
        let session = sampleSession()
        let word = session.resolved.keptWords[5]
        session.cutWord(word)
        #expect(!session.resolved.keptWords.contains(word))
        #expect(session.editor.undoLabel == "Cut words")
    }

    /// Select All picks every word the transcript shows, so the whole video can be subtitled.
    @Test func selectAllSelectsEveryWord() throws {
        let session = sampleSession()
        let kept = session.resolved.keptWords
        session.selectAllWords()
        #expect(session.selection == .words(from: kept.first!, through: kept.last!))
        #expect(session.canAddCaptions)
    }

    @Test func anotherVideosLengthFollowsItsEdits() throws {
        let session = sampleSession()
        let main = session.videoID
        let copyID = try #require(session.duplicateVideo(main))
        session.switchVideo(main)
        let copy = try #require(session.project.video(copyID))
        let length = session.duration(of: copy)
        #expect(abs(length - session.resolved.duration) < 0.001)

        // Cut words in the copy; its row in the library shows the new length.
        session.switchVideo(copyID)
        let kept = session.resolved.keptWords
        session.perform(.deleteWords(copyID, from: kept[3], through: kept[6]), label: "Delete")
        session.switchVideo(main)
        let shorter = session.duration(of: try #require(session.project.video(copyID)))
        #expect(shorter < length - 0.1)
    }

    @Test func transcriptionProgressUpdatesTheTranscript() throws {
        // A recording with no transcript yet shows a placeholder with its progress.
        var (project, _) = SampleProject.make()
        let source = project.videos[0].spine[0].source
        project.transcripts.removeAll { $0.source == source }
        let session = EditorSession(project: project)
        func progress() -> Double? {
            session.scriptTokens.lazy.compactMap { if case .transcribing(let s, let p) = $0, s == source { p } else { nil } }.first
        }
        #expect(progress() == -1)
        session.transcribing[source] = 0.25
        #expect(progress() == 0.25)
        session.transcribing[source] = 0.5
        #expect(progress() == 0.5)
    }
}

/// The single-key shortcuts shared by the transcript and the timeline.
@MainActor
@Suite struct ShortcutKeyTests {
    @Test func lettersDoTheirJob() {
        let session = sampleSession()
        session.seek(to: 10)
        #expect(session.handleShortcutKey("l"))
        #expect(abs(session.playhead - 15) < 0.01)
        #expect(session.handleShortcutKey("J"))                 // capitals work too
        #expect(abs(session.playhead - 10) < 0.01)

        let pieces = session.video.spine.count
        #expect(session.handleShortcutKey("s"))
        #expect(session.video.spine.count == pieces + 1)

        #expect(session.handleShortcutKey("m"))                 // opens the marker's note sheet
        #expect(session.markerDraft?.isNew == true)
        session.markerDraft = nil

        #expect(session.handleShortcutKey(";"))
        #expect(session.comboPaletteShown)
    }

    @Test func otherKeysAreLeftToTheView() {
        let session = sampleSession()
        for key in ["x", "a", "1", " "] { #expect(!session.handleShortcutKey(key)) }
    }
}

/// Item edits that used to be written inside the inspector views.
@MainActor
@Suite struct ItemEditTests {
    @Test func pinningToTimeAndBackKeepsTheTimes() throws {
        let session = sampleSession()
        let id = try #require(SampleProject.titleItem(in: session.project))
        let before = try #require(session.resolved.itemTimes[id])
        session.setMoveWithSpeech(try #require(session.video.item(id)?.item), false)
        let pinned = try #require(session.video.item(id)?.item)
        #expect(pinned.start.isAbsolute && pinned.end.isAbsolute)
        session.setMoveWithSpeech(pinned, true)
        let attached = try #require(session.video.item(id)?.item)
        #expect(!attached.start.isAbsolute)
        let after = try #require(session.resolved.itemTimes[id])
        #expect(abs(after.start - before.start) < 0.001 && abs(after.end - before.end) < 0.001)
    }
}

/// Right-click a layer's name: New Layer and Delete Layer.
@Suite struct LayerMenuTests {
    @Test func addingAndDeletingALayerIsOneUndoStepEach() throws {
        let session = sampleSession()
        let before = session.video.layers.count
        session.addLayer(.music)
        let added = try #require(session.video.layers.last)
        #expect(added.kind == .music && added.name == "Music" && added.items.isEmpty)

        // Deleting the layer with the selected title clears the selection.
        let title = try #require(SampleProject.titleItem(in: session.project))
        let titleLayer = try #require(session.video.item(title)?.layer)
        session.selection = .item(title)
        session.deleteLayer(titleLayer.id)
        #expect(session.video.layer(titleLayer.id) == nil)
        #expect(session.selection == .none)
        #expect(session.video.layers.count == before)

        session.undo()
        #expect(session.video.layer(titleLayer.id)?.items.contains { $0.id == title } == true)
    }
}

extension LayerMenuTests {
    @Test func renamingIgnoresBlankNames() throws {
        let session = sampleSession()
        session.addLayer(.sound)
        let id = try #require(session.video.layers.last?.id)
        session.renameLayer(id, to: "  Game audio ")
        #expect(session.video.layer(id)?.name == "Game audio")
        session.renameLayer(id, to: "   ")
        #expect(session.video.layer(id)?.name == "Game audio")
    }
}
