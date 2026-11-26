import Foundation
import Observation

/// The timeline's own view state: which stretch of the video is visible, and the snapping
/// toggle. It's shared by the SwiftUI header (range label, zoom slider) and the AppKit body,
/// so it's a small `@Observable` class: when the body pans, the header's label updates, and
/// when the slider moves, the body redraws.
///
/// This is UI state only, so it lives in the view rather than in the project or the session.
@MainActor
@Observable
final class TimelineViewport {
    /// Timeline time (seconds) at the left edge of the lanes.
    var visibleStart: Double = 0
    /// How many seconds fit across the lanes. Smaller = zoomed in.
    var visibleDuration: Double = 40
    /// Snapping toggle in the header: scrubbing snaps to cuts, gaps and clip edges.
    var snapping = true
    /// Length of the video; kept up to date by the timeline body after each edit.
    var totalDuration: Double = 0

    /// Set once the body has placed the first view around the playhead.
    @ObservationIgnored private(set) var hasInitialRange = false

    /// Most zoomed in: 2 seconds across the lanes.
    static let minimumVisible: Double = 2
    /// The mockup shows 40 s (02:00 – 02:40) at the default zoom.
    static let defaultVisible: Double = 40

    /// Most zoomed out: the whole video plus a little room at the end.
    var maximumVisible: Double { max(totalDuration * 1.05, Self.minimumVisible * 2) }

    /// First view: ~40 s around the playhead (the mockup puts the playhead about a third in),
    /// or the whole video when it's shorter than that.
    func placeInitialRange(playhead: Double) {
        guard !hasInitialRange, totalDuration > 0 else { return }
        hasInitialRange = true
        visibleDuration = min(Self.defaultVisible, maximumVisible)
        // Start on a round 5 s mark so the ruler labels look tidy.
        let start = playhead - visibleDuration * 0.35
        visibleStart = (start / 5).rounded(.down) * 5
        clamp()
    }

    /// Keeps the range inside the video (with a little slack past the end).
    func clamp() {
        visibleDuration = min(max(visibleDuration, Self.minimumVisible), maximumVisible)
        let maxStart = max(0, totalDuration + visibleDuration * 0.05 - visibleDuration)
        visibleStart = min(max(0, visibleStart), maxStart)
    }

    var visibleEnd: Double { visibleStart + visibleDuration }

    /// Zooms to a new visible duration, keeping `anchor` (a timeline time) at the same
    /// fraction across the lanes, so the thing under the cursor stays put.
    func zoom(to duration: Double, keeping anchor: Double) {
        let fraction = visibleDuration > 0 ? (anchor - visibleStart) / visibleDuration : 0.5
        visibleDuration = min(max(duration, Self.minimumVisible), maximumVisible)
        visibleStart = anchor - fraction * visibleDuration
        clamp()
    }

    /// The zoom slider's position, 0 (whole video) … 1 (2 s). Logarithmic, so each step of
    /// the slider zooms by the same factor.
    var zoomLevel: Double {
        let lo = Self.minimumVisible, hi = maximumVisible
        guard hi > lo else { return 1 }
        return log(hi / visibleDuration) / log(hi / lo)
    }

    /// Moves the zoom slider, keeping `anchor` (normally the playhead) in place if it's
    /// visible, otherwise zooming around the centre.
    func setZoomLevel(_ level: Double, around anchor: Double) {
        let lo = Self.minimumVisible, hi = maximumVisible
        let duration = hi * pow(lo / hi, min(max(level, 0), 1))
        let visible = anchor >= visibleStart && anchor <= visibleEnd
        zoom(to: duration, keeping: visible ? anchor : visibleStart + visibleDuration / 2)
    }

    /// Scrolls so `time` is visible. Used for auto-paging during playback and when the
    /// playhead jumps somewhere off screen (e.g. clicking a word in the transcript).
    func reveal(_ time: Double) {
        guard time < visibleStart || time > visibleStart + visibleDuration * 0.97 else { return }
        visibleStart = time - visibleDuration * 0.05
        clamp()
    }
}
