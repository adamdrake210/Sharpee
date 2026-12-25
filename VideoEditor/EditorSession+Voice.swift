import Foundation
import EditorCore

/// Voice Clean-up, the voice compressor and Lift quiet voices (AUD-002/003), set per recording in the scene
/// inspector. Switching them on makes a cleaned copy of the recording's sound in the
/// background (a "job"); until it's ready, the recording plays its own sound.
extension EditorSession {
    /// Changes a recording's voice clean-up. One undoable edit.
    func setVoiceCleanup(_ source: SourceID, _ cleanup: VoiceCleanup) {
        let old = project.source(source)?.voice ?? VoiceCleanup()
        let label: String = {
            if cleanup.compress != old.compress { return cleanup.compress ? "Even out voice" : "Don't even out voice" }
            if cleanup.lift != old.lift { return cleanup.lift ? "Lift quiet voices" : "Don't lift quiet voices" }
            if (cleanup.noiseRemoval > 0) != (old.noiseRemoval > 0) { return cleanup.noiseRemoval > 0 ? "Voice Clean-up" : "Voice Clean-up off" }
            return "Voice Clean-up strength"
        }()
        perform(.setVoiceCleanup(source, cleanup), label: label)
    }

    /// Starts making the cleaned copy for every recording that needs one and doesn't have it.
    /// Called after every change; finished copies are kept (one per combination of settings),
    /// so switching back and forth or undoing is instant.
    func prepareVoiceCopies() {
        guard let packageURL else { return }
        let used = resolved.usedSources         // (a Set: build it once, not per source)
        for source in project.sources where used.contains(source.id) {
            guard let cleanup = source.voice, cleanup.isOn, cleaningVoice[source.id] == nil,
                  let media = MediaFiles.url(for: source, package: packageURL) else { continue }
            let output = VoiceProcessor.cacheURL(package: packageURL, source: source.id, cleanup: cleanup)
            guard !FileManager.default.fileExists(atPath: output.path), !failedVoiceCopies.contains(output) else { continue }
            let id = source.id
            let words = project.transcript(for: id)?.words.map(\.range) ?? []   // for Lift quiet voices
            cleaningVoice[id] = 0
            startJob { [weak self] in
                do {
                    try await VoiceProcessor.render(mediaURL: media, cleanup: cleanup, words: words, to: output) { p in
                        Task { @MainActor in if self?.cleaningVoice[id] != nil { self?.cleaningVoice[id] = p } }
                    }
                } catch {
                    self?.failedVoiceCopies.insert(output)
                    self?.lastError = "Voice Clean-up for \(source.name) failed: \(error.localizedDescription)"
                }
                guard let self else { return }
                self.cleaningVoice[id] = nil
                // Play the new copy (or make the next one, if the settings changed meanwhile).
                self.playback?.update(resolved: self.resolved, project: self.project, package: self.packageURL, playhead: self.playhead)
                self.prepareVoiceCopies()
            }
        }
    }
}
