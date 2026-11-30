import SwiftUI
import EditorCore

/// "Fix sync" for a recording already made: when the sound runs ahead of the picture (lips
/// move after the words), the picture is played a little earlier. Takes recorded with an
/// iPhone as the camera before the recorder's clap check existed need this (about 0.35 s).
/// Nothing in the file changes and the sound stays put, so the transcript and cuts still fit.
extension EditorSession {
    /// Sets how late a recording's picture is (nil or 0 = in sync). One undoable edit.
    func setPictureDelay(_ source: SourceID, _ delay: Double?) {
        perform(.setPictureDelay(source, delay), label: delay == nil || delay == 0 ? "Undo sync fix" : "Fix sync")
    }

    /// The delay the recorder's clap check measured, for a one-click fix (the biggest if
    /// several cameras were checked; nil if none were).
    static var measuredPictureDelay: Double? {
        let delays = UserDefaults.standard.dictionary(forKey: "RecorderPictureDelays") as? [String: Double] ?? [:]
        return delays.values.filter { $0 > 0.01 }.max()
    }
}

/// The "Sound and picture" section of the scene and media inspectors.
struct SyncSection: View {
    let session: EditorSession
    let source: SourceMedia
    /// The slider's value while it's being dragged (the edit is made when it's let go).
    @State private var draft: Double?

    /// Steps of 10 ms (a third of a frame at 30 fps).
    private static let step = 0.01

    var body: some View {
        let saved = source.pictureDelay ?? 0
        let value = draft ?? saved
        InspectorSection(title: "Sound and picture") {
            Text("If the words come before the lips move, move the picture earlier until they match. Play it after each change to check.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("Picture late by").font(.system(size: 11))
                Slider(value: Binding(get: { value }, set: { draft = ($0 / Self.step).rounded() * Self.step }),
                       in: 0...1) { editing in
                    if !editing, let d = draft {
                        draft = nil
                        if d != saved { session.setPictureDelay(source.id, d) }
                    }
                }
                .controlSize(.small)
                Text(String(format: "%.2f s", value))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .frame(width: 44, alignment: .trailing)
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
