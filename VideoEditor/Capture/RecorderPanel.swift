import AVFoundation
import SwiftUI
import EditorCore

/// Record ▸ Camera / Screen & Camera / Phone & Camera / Screen only / Voice only: the recorder panel (REC-001, REC-005, REC-008).
struct RecorderPanel: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    private var recorder: Recorder { session.recorder }
    /// Whether the head-and-shoulders outline shows over the camera (remembered; on by default).
    @AppStorage("RecorderFramingGuide", store: .app) private var framingGuide = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let over = recorder.overPlayback {
                overPlaybackHeader(over)
            } else {
                modePicker
            }
            preview
            // Where the take goes, straight under the picture: it's easy to miss further down
            // (a take meant for the scene went on as a small bubble with its sound off).
            if recorder.overPlayback == nil {
                if recorder.mode == .voice { voiceoverOptions } else { placementPicker }
            }
            if let problem = recorder.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let warning = recorder.diskWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark").font(.system(size: 12)).foregroundStyle(.orange)
            }
            devicePickers
            teleprompterRow
            controls
        }
        .padding(16)
        .frame(width: 640)
        .task { await recorder.open(for: session) }
        .onDisappear { recorder.close() }
    }

    /// Phone & Camera: how loud the phone's sound is coming in, and how loud it goes into the
    /// video. The phone itself goes quiet while it's plugged in and recorded.
    private var phoneSoundRow: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Phone sound").font(.system(size: 12))
                Slider(value: $recorder.phoneVolume, in: 0...1)
                    .controlSize(.small)
                    .frame(width: 110)
                    .help("How loud the phone's sound goes into the video. Change it later with the phone scene's Phone sound slider.")
                Text("\(Int((recorder.phoneVolume * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                LevelMeter(level: recorder.phoneLevelInVideo, label: "The phone's sound, at the level it will have in the video")
                    .frame(width: 90, height: 8)
            }
            Toggle("Hear the phone on this Mac", isOn: $recorder.hearPhone)
                .font(.system(size: 12))
                .help("The phone goes silent while it's recorded; this plays its sound on the Mac instead")
            Text("The phone is silent while it's recorded: its sound comes to the Mac instead. Wear headphones, or the microphone hears it too. Keep the phone's meter below your microphone's so your voice stays on top.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Preview with countdown / recording overlay

    private var preview: some View {
        ZStack {
            Rectangle().fill(.black)
            if recorder.mode == .phoneAndCamera {
                phonePreview
            } else if recorder.mode.usesCamera, let capture = recorder.capture {
                cameraPreview(capture)
            } else if recorder.mode == .screenOnly {
                VStack(spacing: 6) {
                    Image(systemName: "display").font(.system(size: 40))
                    Text(screenLabel).font(.system(size: 13))
                }
                .foregroundStyle(.white.opacity(0.8))
            } else if recorder.mode == .voice {
                VStack(spacing: 10) {
                    Image(systemName: "mic.fill").font(.system(size: 40))
                    Text("Voiceover from \(Timecode.string(session.playhead, decimals: 1))").font(.system(size: 13))
                    LevelMeter(level: recorder.level).frame(width: 240, height: 10)
                }
                .foregroundStyle(.white.opacity(0.8))
            }
            if recorder.mode.usesCamera && recorder.mode != .phoneAndCamera {
                if framingGuide && !recorder.showsVideoUnderCamera { FramingGuide() }
                // Top right: turn the outline on or off.
                Button {
                    framingGuide.toggle()
                } label: {
                    Image(systemName: framingGuide ? "person.crop.rectangle.fill" : "person.crop.rectangle")
                        .font(.system(size: 13)).foregroundStyle(.white)
                        .padding(6).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(framingGuide ? "Hide the framing outline" : "Show an outline to centre yourself in the picture")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(8)
            }
            if recorder.mode == .screenAndCamera, recorder.capture != nil, recorder.phase == .previewing {
                Text("Camera · the screen is recorded too: \(screenLabel)")
                    .font(.system(size: 11)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.6), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(8)
            }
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

    /// The camera filling the picture or, recording a camera layer along to the video, the
    /// video playing with the camera as a bubble bottom-right, roughly as the take will look.
    /// The camera stays one view that only changes size: its preview layer can't move between
    /// views (a layer has one parent).
    private func cameraPreview(_ capture: CameraCapture) -> some View {
        let video = recorder.showsVideoUnderCamera ? session.playback?.player : nil
        return GeometryReader { geo in
            let bubble = geo.size.width * 0.3
            ZStack(alignment: .bottomTrailing) {
                if let video { PlayerView(player: video) }
                CameraPreview(layer: capture.previewLayer)
                    .frame(width: video == nil ? geo.size.width : bubble,
                           height: video == nil ? geo.size.height : bubble * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: video == nil ? 0 : 6))
                    .padding(video == nil ? 0 : 12)
            }
        }
    }

    /// Phone & Camera: the phone's screen in the middle and the camera on the right, roughly
    /// as the take will look.
    private var phonePreview: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack {
                Rectangle().fill(Color(white: 0.85))
                if let phone = recorder.phoneCapture {
                    CameraPreview(layer: phone.previewLayer)
                        .frame(width: h * 0.48, height: h)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "iphone").font(.system(size: 40))
                        Text("Plug in your iPhone").font(.system(size: 13))
                    }
                    .foregroundStyle(Color(white: 0.35))
                }
                if let capture = recorder.capture {
                    CameraPreview(layer: capture.previewLayer)
                        .frame(width: h * 0.42, height: h * 0.42 * 9 / 16)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(12)
                }
            }
        }
    }

    private var screenLabel: String {
        if let chosen = recorder.screenTarget, let other = (recorder.apps + recorder.windows).first(where: { $0.target == chosen }) {
            return other.name
        }
        return recorder.displays.first { $0.id == recorder.displayID }.map { "\($0.name), \($0.pixelWidth)×\($0.pixelHeight)" } ?? "the screen"
    }

    // MARK: Recording over playback (REC-010)

    private func overPlaybackHeader(_ over: Recorder.OverPlayback) -> some View {
        @Bindable var recorder = recorder
        let from = Timecode.string(over.start, decimals: 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Record your screen over this").font(.system(size: 15, weight: .semibold))
            Text(over.end.map { "The video plays from \(from) to \(Timecode.string($0, decimals: 1)) while your screen is recorded; it stops by itself at the end. The recording goes over that stretch, locked to what you're saying." }
                 ?? "The video plays from \(from) while your screen is recorded; press Stop (⌘⇧R) when you're done. The recording goes over it, locked to what you're saying.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Record the microphone too", isOn: $recorder.overPlaybackMic)
                .font(.system(size: 12))
                .disabled(recorder.isRecording)
            if recorder.overPlaybackMic {
                Text("Use headphones, or the microphone will pick up the video playing from the speakers.")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }

    // MARK: Mode

    private var modePicker: some View {
        @Bindable var recorder = recorder
        return Picker("", selection: $recorder.mode) {
            ForEach(Recorder.Mode.allCases, id: \.self) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .disabled(recorder.isRecording)
    }

    // MARK: Devices

    private var devicePickers: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 8) {
            if recorder.mode.usesScreen {
                HStack {
                    // A whole display, one app (only its windows), or one window.
                    Picker("Record", selection: $recorder.screenTarget) {
                        Section("Whole screen") {
                            ForEach(recorder.displays) {
                                Text("\($0.name) (\($0.pixelWidth)×\($0.pixelHeight))").tag(Optional(ScreenCapture.Target.display($0.id)))
                            }
                        }
                        if !recorder.apps.isEmpty {
                            Section("App (only its windows)") {
                                ForEach(recorder.apps) { Text($0.name).tag(Optional($0.target)) }
                            }
                        }
                        if !recorder.windows.isEmpty {
                            Section("Window") {
                                ForEach(recorder.windows) { Text($0.name).tag(Optional($0.target)) }
                            }
                        }
                    }
                    Button { Task { await recorder.refreshAppsAndWindows() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("Look again for open apps and windows")
                }
                if case .window = recorder.screenTarget {
                    Text("Just this window, at its own size, even if it's moved or covered. A browser records whichever tab is showing in it.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if case .app = recorder.screenTarget {
                    Text("The screen it's on, showing only this app's windows (everything else left out).")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Hide this window while recording (a small control stays on top; ⌘⇧R stops)", isOn: $recorder.hideWindow)
                    .font(.system(size: 12))
            }
            if recorder.mode == .phoneAndCamera {
                Picker("Phone", selection: $recorder.phoneID) {
                    ForEach(recorder.devices.phones) { Text($0.name).tag(Optional($0.id)) }
                    if recorder.devices.phones.isEmpty { Text("No phone plugged in").tag(String?.none) }
                }
                Text("Its screen and its sound (the app's) are recorded; talk over it with the microphone. Turn on Do Not Disturb on the phone so notifications don't show.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                phoneSoundRow
            }
            if recorder.mode.usesCamera {
                Picker("Camera", selection: $recorder.cameraID) {
                    ForEach(recorder.devices.cameras) { Text($0.name).tag(Optional($0.id)) }
                    if recorder.devices.cameras.isEmpty { Text("No camera found").tag(String?.none) }
                }
            }
            if recorder.mode.usesCamera {
                syncRow
            }
            if recorder.overPlayback == nil || recorder.overPlaybackMic {
            HStack {
                Picker("Microphone", selection: $recorder.micID) {
                    ForEach(recorder.devices.microphones) { Text($0.name).tag(Optional($0.id)) }
                    Text("None").tag(String?.none)
                }
                LevelMeter(level: recorder.level).frame(width: 90, height: 8)
            }
            .disabled(recorder.isRecording)
            }
            // The Mac's own sound (a video in the browser, music), as a separate file.
            HStack {
                Toggle("Record computer sound", isOn: $recorder.computerSound)
                    .font(.system(size: 12))
                Spacer()
                if recorder.computerSound {
                    LevelMeter(level: recorder.computerLevel).frame(width: 90, height: 8)
                }
            }
            if recorder.computerSound {
                Text("Whatever the Mac plays (not this editor) is recorded too, on its own \"Computer sound\" layer, so you can turn it down under your voice afterwards. Headphones stop the microphone hearing it as well.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if recorder.mode.usesCamera && recorder.mode != .phoneAndCamera {
                Text("An iPhone shows up when it's near this Mac, on the same Apple Account, with Continuity Camera on (iPhone Settings ▸ General ▸ AirPlay & Continuity).")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(recorder.isRecording)
    }

    // MARK: Picture/sound sync

    private var cameraName: String {
        recorder.devices.cameras.first { $0.id == recorder.cameraID }?.name ?? "This camera"
    }

    /// How late the camera's pictures are (an iPhone is a few hundred ms behind the mic),
    /// set by a clap check or by hand.
    private var syncRow: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Picture delay").font(.system(size: 12))
                Slider(value: $recorder.pictureDelay, in: 0...1, step: 0.01).frame(width: 140)
                Text(String(format: "%.2f s", recorder.pictureDelay))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                Button(recorder.syncCheck == .listening ? "Clap now…" : "Check with a clap") { recorder.checkSync() }
                    .disabled(recorder.syncCheck == .listening || recorder.micID == nil)
            }
            switch recorder.syncCheck {
            case .idle where recorder.needsSyncCheck:
                // A camera that hasn't been checked, with a separate microphone: say so plainly.
                Label("\(cameraName) hasn't been sync-checked. A camera sends its picture a little late (often 0.1–0.3 s), so with a separate microphone your lips trail your words. Click Check with a clap and clap once, hands in the picture: it's remembered for this camera.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            case .idle:
                Text(recorder.pictureDelay > 0
                     ? String(format: "%@'s picture is moved %.2f s earlier to match the sound (measured with a clap). Check again if you change microphone.", cameraName, recorder.pictureDelay)
                     : "If the sound is ahead of the picture, click Check with a clap, then clap once with your hands in the picture.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .listening:
                Text("Listening… clap once, sharply, with your hands in the picture.")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
            case .done(let text):
                Text(text).font(.system(size: 11)).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            case .failed(let text):
                Text(text).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Where it goes    // MARK: Where it goes

    private var placementPicker: some View {
        @Bindable var recorder = recorder
        // An empty video has nothing for a layer to go over: the take becomes the video.
        if session.video.spine.isEmpty {
            return AnyView(Text("The video is empty, so this take becomes the video.")
                .font(.system(size: 11)).foregroundStyle(.secondary))
        }
        return AnyView(VStack(alignment: .leading, spacing: 6) {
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
            if recorder.playsVideoAlong {
                Toggle("Hear the video while recording", isOn: $recorder.hearVideo)
                    .font(.system(size: 12))
                if recorder.hearVideo {
                    Text("Use headphones, or the microphone will pick up the video playing from the speakers.")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(placementHint)
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let warning = mutedVoiceWarning {
                Label(warning, systemImage: "speaker.slash.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(recorder.isRecording))
    }

    // MARK: Voiceover (Voice only)

    private var voiceoverOptions: some View {
        @Bindable var recorder = recorder
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Video's own sound under it", selection: $recorder.footageSound) {
                ForEach(Recorder.FootageSound.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Hear the video while recording", isOn: $recorder.hearVideo)
                .font(.system(size: 12))
            Text(recorder.hearVideo
                 ? "Use headphones, or the microphone will pick up the video playing from the speakers."
                 : "The video plays silently from the playhead while you talk, so you can time your words to it.")
                .font(.system(size: 11)).foregroundStyle(recorder.hearVideo ? .orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(placementHint)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .disabled(recorder.isRecording)
    }

    // MARK: Teleprompter (REC-011)

    private var teleprompterRow: some View {
        @Bindable var prompter = recorder.prompter
        return HStack(spacing: 8) {
            Toggle("Teleprompter", isOn: $prompter.wanted)
                .font(.system(size: 12))
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .help("Show your script in a window near the camera while you record (⌘⇧T). It's never in a screen recording.")
            Text(prompter.isEmpty
                 ? "Write or paste a script; it scrolls as you say it."
                 : "\(prompter.script.words.count) words, about \(Self.minutes(words: prompter.script.words.count)) to read")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if prompter.wanted {
                Button(prompter.isEditing ? "Done Editing" : "Edit Script") { prompter.isEditing.toggle() }
                    .controlSize(.small)
            }
        }
    }

    /// "1 min 20 s" at an easy speaking pace.
    static func minutes(words: Int) -> String {
        let seconds = Int((Double(words) / 140 * 60).rounded())
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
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
                Button { recorder.record() } label: { Label(recordTitle, systemImage: "record.circle") }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!recorder.canRecord)
                    .help("Start recording after a 3-2-1 countdown (⌘⇧R starts and stops)")
            }
        }
    }
}

extension RecorderPanel {
    /// The Record button says where the take will go.
    var recordTitle: String {
        guard recorder.overPlayback == nil, recorder.mode != .voice, !session.video.spine.isEmpty else { return "Record" }
        return recorder.placement == .scene ? "Record into the Scene" : "Record as a Layer"
    }

    /// As a layer keeping the scene's sound, your own voice in the take isn't heard.
    var mutedVoiceWarning: String? {
        guard recorder.placement == .layer, recorder.sound == .keepScene, recorder.micID != nil,
              recorder.mode != .screenOnly, !session.video.spine.isEmpty else { return nil }
        return "Your voice in this take won't be heard: the layer keeps the scene's sound. Choose \"The recording's sound\", or put it into the scene."
    }

    fileprivate var placementHint: String {
        let at = Timecode.string(session.playhead, decimals: 1)
        switch (recorder.mode, recorder.placement) {
        case (.camera, .scene): return "Goes into the video at the playhead (\(at)); the rest moves later."
        case (.camera, .layer): return "Goes over the video from the playhead (\(at)) as a camera bubble you can move and resize. The video plays here as you record, so you can comment on it; it stops at the end of the video."
        case (.screenAndCamera, .scene): return "The screen goes into the video at \(at), with your camera as a bubble bottom-right (playing the microphone)."
        case (.screenAndCamera, .layer): return "The screen goes over the video from \(at), full frame, with your camera as a bubble on top."
        case (.phoneAndCamera, .scene): return "The phone's screen goes into the video at \(at), in the middle over a background, with your camera in a circle on the right."
        case (.phoneAndCamera, .layer): return "The phone's screen goes over the video from \(at), in the middle, with your camera in a circle on the right."
        case (.screenOnly, .scene): return "The screen goes into the video at the playhead (\(at)); the rest moves later."
        case (.screenOnly, .layer): return "The screen goes over the video from \(at), full frame."
        case (.voice, _): return "Goes on a \"Voiceover\" sound layer from the playhead (\(at)); the video's timing doesn't change. Stop (⌘⇧R) when you're done."
        }
    }
}

/// The live camera picture. Shows the capture's own preview layer, made with the session
/// (see `CameraCapture.previewLayer`): the view never touches the session itself.
struct CameraPreview: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = layer      // a layer-hosting view: set the layer first, then wantsLayer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.layer !== layer { view.layer = layer }
    }
}

/// A small bar showing the microphone level (green, then orange near the top).
struct LevelMeter: View {
    let level: Float       // dB
    var label = "Microphone level"

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(max(0, min(1, (level + 60) / 60)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(Theme.fieldFill))
                Capsule().fill(level > -6 ? Color.orange : Color.green).frame(width: geo.size.width * fraction)
            }
        }
        .help(label)
    }
}
