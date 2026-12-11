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
    @AppStorage("ExportCodec", store: .app) private var codec = ExportCodec.h264.rawValue
    @AppStorage("ExportSubtitles", store: .app) private var subtitles = true
    @AppStorage("YouTubeLoudness", store: .app) private var youTubeReady = true
    @AppStorage("LoudnessTarget", store: .app) private var target = -14.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            if let progress = session.exportJob.progress {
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
                if !translatedNames.isEmpty {
                    Text("Plus \(translatedNames) from your translated subtitles.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Toggle("Make YouTube-ready (\(LoudnessMeter.format(target)))", isOn: $youTubeReady)
                    .help("Brings the whole video to YouTube's loudness and keeps peaks under −1.5 dB")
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

    /// "an English .en.srt and a Czech .cs.srt", for the languages the video has subtitles in.
    private var translatedNames: String {
        guard subtitles else { return "" }
        let languages = Set(session.video.layers.flatMap(\.items).compactMap { item -> Language? in
            if case .captions(let c) = item.content { return c.translateTo }
            return nil
        })
        return Language.allCases.filter(languages.contains)
            .map { "\($0 == .en ? "an" : "a") \($0.name) .\($0.rawValue).srt" }
            .joined(separator: " and ")
    }

    private func chooseFileAndExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        // A Short gets its own name: "My talk - Short 1.mp4".
        panel.nameFieldStringValue = session.suggestedExportName + ".mp4"
        panel.directoryURL = URL.moviesDirectory
        panel.message = "Choose where to save the video."
        dismiss()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.export(to: url, codec: ExportCodec(rawValue: codec) ?? .h264, subtitles: subtitles)
    }
}
