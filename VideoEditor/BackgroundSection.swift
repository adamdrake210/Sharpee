import SwiftUI
import EditorCore

extension EditorSession {
    /// A Phone & Camera take's phone screen ("Take 3 phone"), recorded with its own sound.
    nonisolated static func isPhoneTake(_ source: SourceMedia) -> Bool {
        guard source.kind == .screen, case .recorded = source.location else { return false }
        return source.name.hasSuffix(" phone")
    }

    /// What shows around a phone's screen (or a narrow window) in the open video (REC-012).
    /// One undo step.
    func setBackground(_ background: SceneBackground) {
        guard background != video.shownBackground else { return }
        perform(.setBackground(videoID, background), label: "Background: \(background.name)")
    }

    /// Whether this scene's recording is shown whole with a background around it: a screen
    /// recording (a phone, a window) that's a very different shape from a landscape frame.
    func showsBackground(_ source: SourceMedia) -> Bool {
        guard source.kind == .screen, source.pixelWidth > 0, source.pixelHeight > 0 else { return false }
        return VideoCompositor.oddShape(CGSize(width: source.pixelWidth, height: source.pixelHeight),
                                        canvas: CGSize(width: video.canvas.width, height: video.canvas.height))
    }
}

/// The scene inspector's Background section, for a phone's screen or a narrow window shown
/// whole in the middle of the frame: what fills the sides (the whole video uses one).
struct BackgroundSection: View {
    let session: EditorSession

    private static let choices: [SceneBackground] = [.paper, .blurred, .black]

    var body: some View {
        let current = session.video.shownBackground
        InspectorSection(title: "Background") {
            Picker("Behind the picture", selection: Binding(get: { Self.isColour(current) ? .colour("") : current }, set: { choice in
                if case .colour = choice {
                    session.setBackground(.colour(Self.isColour(current) ? current.key : "#2B2B2B"))
                } else {
                    session.setBackground(choice)
                }
            })) {
                ForEach(Self.choices, id: \.self) { Text($0.name).tag($0) }
                Text("Colour").tag(SceneBackground.colour(""))
            }
            if case .colour(let hex) = current {
                ColorPicker("Colour", selection: Binding(get: { Color(nsColor: NSColor(hex: hex)) }, set: { colour in
                    session.setBackground(.colour(StyleEditing.hex(colour)))
                }), supportsOpacity: false)
            }
            Text("Fills the sides of the frame around a phone's screen or a narrow window, for the whole video.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }

    private static func isColour(_ b: SceneBackground) -> Bool { if case .colour = b { true } else { false } }
}
