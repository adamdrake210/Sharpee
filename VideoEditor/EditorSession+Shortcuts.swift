import AppKit
import EditorCore

/// The single-key shortcuts the transcript and the timeline share (handoff §8). They're not
/// menu shortcuts, so typing the same letters in a text field never triggers them; each view
/// passes its key presses here first and handles only its own keys (Delete, Return, ⌥-arrows).
extension EditorSession {
    /// Handles a plain key press (no ⌘, ⌃ or ⌥). Returns false if the key isn't a shortcut.
    func handleShortcutKey(_ key: String) -> Bool {
        switch key.lowercased() {
        case "j": skip(-5)                          // back 5 s
        case "k": pausePlayback()
        case "l": skip(5)                           // forward 5 s
        case "s": splitAtPlayhead()
        case "c":                                   // captions on the selected words (QUICK-004)
            if canAddCaptions { addCaptionsToSelection() } else { NSSound.beep() }
        case "t":                                   // a title over the selection, or at the playhead
            if canAddTitle { addTitle() } else { NSSound.beep() }
        case "m": addMarkerAtPlayhead()             // a marker with an instruction (FLOW-002)
        case "z":                                   // zoom the selected words, or the scene under the playhead (QUICK-006)
            if selectedWordsTime != nil, case .words = selection { toggleZoomOnSelection() } else { toggleZoomAtPlayhead() }
        case ";": comboPaletteShown = true          // the combo palette (FLOW-001)
        default: return false
        }
        return true
    }
}
