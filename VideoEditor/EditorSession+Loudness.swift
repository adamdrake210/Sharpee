import Foundation

/// "Make YouTube-ready" (AUD-006): the export brings the mix to a loudness target (−14 LUFS by
/// default, YouTube's), keeping peaks under −1.5 dBFS. On by default; switched in the Export
/// popover, the target set in Settings.
extension EditorSession {
    /// The loudness the export aims for, in LUFS.
    static var loudnessTarget: Double {
        get { UserDefaults.standard.object(forKey: "LoudnessTarget") as? Double ?? -14 }
        set { UserDefaults.standard.set(newValue, forKey: "LoudnessTarget") }
    }

    /// Whether the export is made YouTube-ready.
    var youTubeLoudness: Bool {
        // (also set by the toolbar meter and the Export popover)
        UserDefaults.standard.object(forKey: "YouTubeLoudness") as? Bool ?? true
    }
}
