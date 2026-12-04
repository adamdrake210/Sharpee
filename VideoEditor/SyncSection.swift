import SwiftUI
import EditorCore

/// The "Sound and picture" section of the scene and media inspectors.
struct SyncSection: View {
    let session: EditorSession
    let source: SourceMedia
    /// Steps of 10 ms (a third of a frame at 30 fps).
    private static let step = 0.01

    var body: some View {
        let saved = source.pictureDelay ?? 0
        InspectorSection(title: "Sound and picture") {
            Text("If the words come before the lips move, move the picture earlier until they match. Play it after each change to check.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            DraftSlider(saved: saved, in: 0...1, round: { ($0 / Self.step).rounded() * Self.step }) {
                session.setPictureDelay(source.id, $0)
            } content: { value, slider in
                HStack(spacing: 6) {
                    Text("Picture late by").font(.system(size: 11))
                    slider
                    Text(String(format: "%.2f s", value))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(Theme.secondaryLabel))
                        .frame(width: 44, alignment: .trailing)
                }
            }
            HStack(spacing: 6) {
                // Fine steps, for the last bit of matching by eye.
                Button { session.setPictureDelay(source.id, max(0, saved - Self.step)) } label: { Image(systemName: "minus") }
                    .disabled(saved <= 0).help("10 ms less")
                Button { session.setPictureDelay(source.id, min(1, saved + Self.step)) } label: { Image(systemName: "plus") }
                    .disabled(saved >= 1).help("10 ms more")
                Spacer()
                if let measured = EditorSession.measuredPictureDelay, abs(measured - saved) > 0.005 {
                    Button(String(format: "Use %.2f s", measured)) { session.setPictureDelay(source.id, measured) }
                        .help("The delay the recorder's clap check measured for your camera")
                }
                if saved != 0 {
                    Button("Reset") { session.setPictureDelay(source.id, nil) }
                        .help("Play the picture as it was recorded")
                }
            }
            .controlSize(.small)
        }
    }
}
