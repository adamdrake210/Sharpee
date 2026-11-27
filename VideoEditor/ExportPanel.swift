import AppKit
import SwiftUI
import EditorCore

/// The Export popover (EXP-001, CAP-006): format, subtitles, then a save panel. While an
/// export runs it shows progress and Cancel instead.
///
/// Captions are drawn into the video. Not in the export yet: titles, images and other layers
/// (they're drawn over the preview, not by the compositor); the panel says so when the video
/// has any.
struct ExportPanel: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ExportCodec") private var codec = ExportCodec.h264.rawValue
    @AppStorage("ExportSubtitles") private var subtitles = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            if let progress = session.exportProgress {
                ProgressView(value: progress) {
                    Text("Exporting… \(Int(progress * 100))%").font(.system(size: 12))
                }
                HStack {
                    Spacer()
                    Button("Cancel Export") { session.cancelExport() }
                }
            } else {
                Text("1080p · \(frameRate) · from the original files")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Picker("Format", selection: $codec) {
                    ForEach(ExportCodec.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Subtitles file (.srt) from the transcript", isOn: $subtitles)
                if hasEnglish {
                    Text("Plus an English .en.srt from your English subtitles.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if hasOverlays {
                    Text("Titles, images and other layers aren't exported yet (captions are).")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if let blocker = session.exportBlocker {
                    Text(blocker).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                    Button("Export…") { chooseFileAndExport() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.exportBlocker != nil)
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private var frameRate: String {
        let fps = session.project.sources.first { $0.kind != .image && !$0.isBlank }?.fps ?? 30
        return fps.rounded() == fps ? "\(Int(fps)) fps" : String(format: "%.2f fps", fps)
    }

    private var hasOverlays: Bool {
        session.video.layers.contains { $0.kind != .caption && !$0.items.isEmpty }
    }

    private var hasEnglish: Bool {
        subtitles && session.video.layers.contains { $0.items.contains {
            if case .captions(let c) = $0.content { return c.translateTo == .en }
            return false
        } }
    }

    private func chooseFileAndExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        panel.nameFieldStringValue = "\(session.project.name).mp4"
        panel.directoryURL = URL.moviesDirectory
        panel.message = "Choose where to save the video."
        dismiss()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.export(to: url, codec: ExportCodec(rawValue: codec) ?? .h264, subtitles: subtitles)
    }
}
