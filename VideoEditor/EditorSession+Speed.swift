import Foundation
import EditorCore

/// Speed changes and freeze frames: the selection played faster or slower (e.g. a screen
/// recording at 2×), or the picture held still at the playhead while you talk over it.
extension EditorSession {
    /// Speeds offered in the menus, as (speed, menu name).
    static let speedChoices: [(speed: Double, name: String)] = [
        (0.5, "0.5× (Slow Motion)"), (1.25, "1.25×"), (1.5, "1.5×"), (2, "2×"), (3, "3×"), (4, "4×"),
    ]
    /// Freeze frame lengths offered in the menus, in seconds.
    static let freezeChoices: [Double] = [1, 2, 3, 5]

    /// Plays the selection (transcript words or a timeline stretch) at `speed`; nil or 1 =
    /// normal. Words, captions and word-anchored items follow.
    func setSpeed(_ speed: Double?) {
        guard let range = selectedTimeRange else { return }
        let normal = speed == nil || speed == 1
        perform(.setSpeed(videoID, range, normal ? nil : speed),
                label: normal ? "Normal speed" : "Speed \(Self.speedName(speed ?? 1))")
    }

    /// Holds the picture at the playhead for `seconds`, silent; what follows moves later.
    func insertFreeze(seconds: Double) {
        perform(.insertFreeze(videoID, at: playhead, duration: seconds), label: "Freeze frame")
    }

    /// "2×", "1.25×", "0.5×".
    static func speedName(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}
