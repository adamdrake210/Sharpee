import AVFoundation
import SwiftUI
import EditorCore

/// Record ▸ Camera: the recorder panel (REC-001, REC-005, REC-008).
struct RecorderPanel: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    private var recorder: Recorder { session.recorder }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            if let problem = recorder.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let warning = recorder.diskWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark").font(.system(size: 12)).foregroundStyle(.orange)
            }
            devicePickers
            placementPicker
            controls
        }
        .padding(16)
        .frame(width: 640)
        .task { await recorder.open(for: session) }
        .onDisappear { recorder.close() }
    }

    // MARK: Preview with countdown / recording overlay

    private var preview: some View {
        ZStack {
            Rectangle().fill(.black)
            if let capture = recorder.capture { CameraPreview(session: capture.session) }
            switch recorder.phase {
            case .countdown(let n):
                Text("\(n)").font(.system(size: 120, weight: .bold)).foregroundStyle(.white).shadow(radius: 8)
            case .recording, .paused, .finishing:
                VStack {
                    HStack(spacing: 6) {
                        Circle().fill(recorder.phase == .recording ? Color.red : Color.gray).frame(width: 10, height: 10)
                        Text(Timecode.string(recorder.elapsed, decimals: 0)).monospacedDigit()
                        if recorder.phase == .paused { Text("Paused") }
                        if recorder.phase == .finishing { Text("Saving…") }
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(10)
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                EmptyView()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Devices

    private var devicePickers: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Camera", selection: $recorder.cameraID) {
                ForEach(recorder.devices.cameras) { Text($0.name).tag(Optional($0.id)) }
                if recorder.devices.cameras.isEmpty { Text("No camera found").tag(String?.none) }
            }
            HStack {
                Picker("Microphone", selection: $recorder.micID) {
                    ForEach(recorder.devices.microphones) { Text($0.name).tag(Optional($0.id)) }
                    Text("None").tag(String?.none)
                }
                LevelMeter(level: recorder.level).frame(width: 90, height: 8)
            }
            .disabled(recorder.isRecording)
            Text("An iPhone shows up when it's near this Mac, on the same Apple Account, with Continuity Camera on (iPhone Settings ▸ General ▸ AirPlay & Continuity).")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(recorder.isRecording)
    }

    // MARK: Where it goes

    private var placementPicker: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Put it", selection: $recorder.placement) {
                Text("Into the scene").tag(RecordingPlacement.scene)
                Text("As a layer").tag(RecordingPlacement.layer)
            }
            .pickerStyle(.segmented)
            if recorder.placement == .layer {
                Picker("Sound", selection: $recorder.sound) {
                    Text("Keep the scene's sound").tag(RecordingSound.keepScene)
                    Text("The recording's sound").tag(RecordingSound.recording)
                    Text("Both").tag(RecordingSound.both)
                }
            }
            Text(recorder.placement == .scene
                 ? "Goes into the video at the playhead (\(Timecode.string(session.playhead, decimals: 1))); the rest moves later."
                 : "Goes over the video from the playhead (\(Timecode.string(session.playhead, decimals: 1))) as a camera bubble you can move and resize.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .disabled(recorder.isRecording)
    }

    // MARK: Buttons

    private var controls: some View {
        HStack {
            Button("Close") { dismiss() }
                .disabled(recorder.isRecording)
            Spacer()
            switch recorder.phase {
            case .recording, .paused:
                Button(recorder.phase == .paused ? "Resume" : "Pause") { recorder.pauseOrResume() }
                Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .buttonStyle(.borderedProminent).tint(.red)
            case .countdown:
                Button("Cancel") { recorder.cancelCountdown() }
            case .finishing:
                ProgressView().controlSize(.small)
            default:
                Button { recorder.record() } label: { Label("Record", systemImage: "record.circle") }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(recorder.problem != nil || recorder.capture == nil)
                    .help("Start recording after a 3-2-1 countdown (⌘⇧R starts and stops)")
            }
        }
    }
}

/// The live camera picture.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.layer as? AVCaptureVideoPreviewLayer)?.session = session
    }
}

/// A small bar showing the microphone level (green, then orange near the top).
struct LevelMeter: View {
    let level: Float       // dB

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(max(0, min(1, (level + 60) / 60)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(Theme.fieldFill))
                Capsule().fill(level > -6 ? Color.orange : Color.green).frame(width: geo.size.width * fraction)
            }
        }
        .help("Microphone level")
    }
}
