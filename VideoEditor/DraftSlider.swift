import SwiftUI
import EditorCore

/// A slider that makes its edit once, when it's let go, instead of on every step of the drag
/// (which would fill the undo history and rebuild the video each time). While it's dragged it
/// holds the value itself (the draft), so the labels next to it can show the live value.
///
/// `content` gets the value to show (the draft while dragging, otherwise the saved one) and
/// the slider, and lays them out:
///
///     DraftSlider(saved: volume, in: 0...2, round: snapToPercent) { setVolume($0) } content: { value, slider in
///         HStack { Text("\(Int(value * 100))%"); slider }
///     }
struct DraftSlider<Content: View>: View {
    let saved: Double
    let range: ClosedRange<Double>
    /// Rounds each value while dragging (e.g. to whole percent).
    let round: (Double) -> Double
    /// Called on release, only if the value changed.
    let commit: (Double) -> Void
    let content: (_ value: Double, _ slider: AnyView) -> Content
    @State private var draft: Double?

    init(saved: Double, in range: ClosedRange<Double>, round: @escaping (Double) -> Double = { $0 },
         commit: @escaping (Double) -> Void, @ViewBuilder content: @escaping (_ value: Double, _ slider: AnyView) -> Content) {
        self.saved = saved; self.range = range; self.round = round; self.commit = commit; self.content = content
    }

    var body: some View {
        let value = draft ?? saved
        let slider = Slider(value: Binding(get: { value }, set: { draft = round($0) }), in: range) { editing in
            if !editing, let v = draft {
                draft = nil
                if v != saved { commit(v) }
            }
        }
        content(value, AnyView(slider.controlSize(.small)))
    }
}

/// Rounding for sliders: to steps of `step` (0.01 = whole percent, 0.1 = tenths…).
/// (Multiplies by 100 and divides back, rather than dividing by 0.01, so 1.11 comes out as
/// exactly 1.11 and matches presets.)
func roundTo(_ v: Double, step: Double) -> Double {
    let perUnit = (1 / step).rounded()
    return (v * perUnit).rounded() / perUnit
}

/// Volume slider values: whole percent, sticking at 100% when close to it.
func snapVolume(_ v: Double) -> Double {
    let r = roundTo(v, step: 0.01)
    return abs(r - 1) < 0.04 ? 1 : r
}

/// A sound level, 0–200%, with a mute button (unmuting goes back to 100%). Used by scenes
/// and by sound and video items.
struct VolumeRow: View {
    let saved: Double
    /// The mute button's help text when not muted ("Mute this scene").
    var muteHelp = "Mute"
    var unmuteHelp = "Unmute"
    let set: (Double) -> Void

    var body: some View {
        DraftSlider(saved: saved, in: 0...Segment.maxVolume, round: snapVolume, commit: set) { volume, slider in
            HStack(spacing: 8) {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 44, alignment: .leading)
                slider
                Button {
                    set(saved == 0 ? 1 : 0)
                } label: {
                    Image(systemName: volume == 0 ? "speaker.slash" : "speaker.wave.2").frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(saved == 0 ? unmuteHelp : muteHelp)
            }
        }
    }
}

/// "Strength" for background blur (scenes and camera videos on layers).
struct BlurStrengthRow: View {
    let saved: Double
    let set: (Double) -> Void

    var body: some View {
        DraftSlider(saved: saved, in: Blur.radii, round: { $0.rounded() }, commit: set) { radius, slider in
            HStack(spacing: 8) {
                Text("Strength").font(.system(size: 11))
                slider
                Text("\(Int(radius))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .frame(width: 24, alignment: .trailing)
            }
        }
    }
}
