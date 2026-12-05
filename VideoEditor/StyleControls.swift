import SwiftUI
import EditorCore

/// The controls the caption and title style editors share: a slider, a colour well and a
/// weight picker. Changes show at once (as a draft of the style) and are saved as one edit:
/// a slider when it's let go, a colour when the colour panel stops changing.
@MainActor
struct StyleControls<Style> {
    /// The style shown (the draft while something is being changed).
    let style: Style
    let draft: Binding<Style?>
    /// "Caption" or "Title", for the undo labels ("Caption size").
    let kind: String
    let session: EditorSession
    /// Where the session keeps the colour's pending save (one per editor).
    let colorCommit: ReferenceWritableKeyPath<EditorSession, Task<Void, Never>?>
    /// Saves a changed style, with an undo label.
    let save: (Style, String) -> Void

    /// A labelled slider: while dragging it changes the draft only; on release it saves.
    func slider(_ label: String, _ value: WritableKeyPath<Style, Double>, _ range: ClosedRange<Double>,
                format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(format(style[keyPath: value])).foregroundStyle(Color(Theme.secondaryLabel))
            }
            .font(.system(size: 11))
            Slider(value: Binding(get: { style[keyPath: value] }, set: { v in
                var s = style; s[keyPath: value] = v; draft.wrappedValue = s
            }), in: range) { editing in
                if !editing, let d = draft.wrappedValue {
                    draft.wrappedValue = nil
                    save(d, "\(kind) \(label.lowercased())")
                }
            }
            .controlSize(.small)
        }
    }

    func colorWell(_ label: String, _ path: WritableKeyPath<Style, String>) -> some View {
        ColorPicker(label, selection: Binding(get: { Color(cgColor: CaptionRenderer.color(style[keyPath: path])) },
                                              set: { c in
            // The colour panel sends a stream of changes: show them at once, save when it settles.
            let hex = StyleEditing.hex(c)
            guard hex != style[keyPath: path] else { return }
            var s = style; s[keyPath: path] = hex; draft.wrappedValue = s
            session[keyPath: colorCommit]?.cancel()
            session[keyPath: colorCommit] = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let d = draft.wrappedValue else { return }
                draft.wrappedValue = nil
                save(d, "\(kind) colour")
            }
        }), supportsOpacity: false)
        .font(.system(size: 12))
    }

    /// Regular … Black, as the nearest of the font's weights.
    func weightPicker(_ path: WritableKeyPath<Style, Double>) -> some View {
        let weights = StyleEditing.weights
        let current = style[keyPath: path]
        return Picker("Weight", selection: Binding(get: { weights.min { abs($0.1 - current) < abs($1.1 - current) }!.1 },
                                                   set: { w in var s = style; s[keyPath: path] = w; save(s, "\(kind) weight") })) {
            ForEach(weights, id: \.1) { Text($0.0).tag($0.1) }
        }
    }
}

/// Values the style editors share.
enum StyleEditing {
    /// Weight names and the font weights they stand for.
    /// (The light ones follow the usual font names: Thin is weight 100, Extra light 200, Light 300.)
    static let weights: [(String, Double)] = [("Thin", -0.8), ("Extra light", -0.6), ("Light", -0.4),
                                              ("Regular", 0), ("Medium", 0.23), ("Semibold", 0.3),
                                              ("Bold", 0.4), ("Heavy", 0.56), ("Black", 0.62)]

    /// "#RRGGBB" for a colour (as styles store colours).
    static func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
