import SwiftUI
import EditorCore

/// The scene inspector's Colour section (FX-002): Neutralise in one click, sliders for white
/// balance, exposure, contrast and saturation, and the same colour for every scene of the
/// recording (scenes of one recording were usually lit the same). Each slider saves once, on
/// release (`DraftSlider`), and the preview shows the change once it's saved.
struct ColourSection: View {
    let session: EditorSession
    /// A piece of the scene (every piece carries the same colour).
    let segment: Segment

    private var color: ColorAdjust { segment.color ?? ColorAdjust() }

    var body: some View {
        let measuring = session.isNeutralising(segment.id)
        // The scenes "Same for the Recording" would change.
        let sameRecording = session.video.spine.filter { $0.source == segment.source }
        InspectorSection(title: "Colour") {
            HStack(spacing: 6) {
                Button {
                    session.neutraliseScene(segment.id)
                } label: {
                    HStack(spacing: 4) {
                        if measuring { ProgressView().controlSize(.mini) } else { Image(systemName: "wand.and.stars") }
                        Text("Neutralise")
                    }
                }
                .disabled(measuring)
                .help("Balance this scene's colours and brightness: makes its average colour neutral grey and evens out its exposure")
                Spacer()
                Button("Reset") { session.setSceneColor(segment.id, nil, label: "Reset colour") }
                    .disabled(segment.color == nil)
                    .help("Back to the colours as recorded, for this scene")
            }
            .controlSize(.small)

            row("Temperature", \.temperature, in: ColorAdjust.unitRange, help: "Cooler (blue) or warmer (orange)")
            row("Tint", \.tint, in: ColorAdjust.unitRange, help: "Greener or more magenta")
            row("Exposure", \.exposure, in: ColorAdjust.exposureRange, step: 0.05, help: "Darker or brighter, in stops")
            row("Contrast", \.contrast, in: ColorAdjust.unitRange, help: "Flatter or punchier")
            row("Saturation", \.saturation, in: ColorAdjust.unitRange, help: "Less or more colour")

            if sameRecording.count > 1 {
                HStack(spacing: 6) {
                    Text("Recording").font(.system(size: 11))
                    Spacer()
                    Button("Use for All Its Scenes") { session.setRecordingColor(segment.source, segment.color) }
                        .disabled(sameRecording.allSatisfy { $0.color == segment.color })
                        .help("Give every scene of this recording in this video the same colour as this one")
                }
                .controlSize(.small)
            }
        }
    }

    /// One slider: shows the value as −100…100 (or stops for exposure), sticks at 0 near the
    /// middle, and saves the whole colour with that value changed.
    private func row(_ name: String, _ key: WritableKeyPath<ColorAdjust, Double>, in range: ClosedRange<Double>,
                     step: Double = 0.01, help: String) -> some View {
        DraftSlider(saved: color[keyPath: key], in: range, round: { v in
            let r = roundTo(v, step: step)
            return abs(r) < step * 3 ? 0 : r
        }, commit: { value in
            var changed = color
            changed[keyPath: key] = value
            session.setSceneColor(segment.id, changed, label: name)
        }) { value, slider in
            HStack(spacing: 8) {
                Text(name).font(.system(size: 11)).frame(width: 68, alignment: .leading)
                slider
                Text(Self.format(value, stops: key == \ColorAdjust.exposure))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .frame(width: 34, alignment: .trailing)
            }
            .help(help)
        }
    }

    /// "+0.50" for exposure (stops), "−25" for the others (percent of the slider).
    static func format(_ v: Double, stops: Bool) -> String {
        if v == 0 { return "0" }
        let sign = v > 0 ? "+" : "−"
        return stops ? sign + String(format: "%.2f", abs(v)) : sign + "\(Int((abs(v) * 100).rounded()))"
    }
}
