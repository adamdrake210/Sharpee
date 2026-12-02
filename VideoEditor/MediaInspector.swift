import SwiftUI
import EditorCore

/// Inspector for a video or image on a layer (OVL-001, OVL-005, OVL-006): green-screen
/// removal (FX-003), size and position. Every change is one undoable edit.
struct MediaInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer

    /// The slider values while dragging (saved on release).
    @State private var scaleDraft: Double?
    @State private var rangeDraft: Double?
    @State private var volumeDraft: Double?
    @State private var fadeInDraft: Double?
    @State private var fadeOutDraft: Double?
    @State private var duckDraft: Double?

    /// Pictures get green screen and size; sounds only a level.
    private var isVisual: Bool { !layer.kind.isAudio && source?.kind != .audio }
    private var hasSound: Bool { source?.kind != .image }

    private var source: SourceMedia? {
        if case .media(let id, _) = item.content { return session.project.source(id) }
        return nil
    }
    /// Height ÷ width of the picture, as a fraction of the frame (for centring).
    private var heightPerWidth: Double {
        guard let s = source, s.pixelWidth > 0 else { return 9.0 / 16 }
        let canvas = session.video.canvas
        return Double(s.pixelHeight) / Double(s.pixelWidth) * Double(canvas.width) / Double(canvas.height)
    }

    /// Slider values in whole percent, sticking at 100% when close to it.
    static func snap(_ v: Double) -> Double {
        let r = (v * 100).rounded() / 100
        return abs(r - 1) < 0.04 ? 1 : r
    }

    var body: some View {
        VStack(spacing: 0) {
            InspectorHeader(session: session, item: item, layer: layer, title: source?.name ?? "Media")
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    if let source, case .recorded = source.location {
                        RecordingPlacementSection(session: session, source: source, isScene: false, item: item)
                    }
                    if hasSound { volumeSection; fadeSection; duckSection }
                    // Studio Sound for a voiceover (or any recorded sound; not library music).
                    if hasSound, let source, !MediaLibrary.contains(source.location.path) {
                        VoiceSection(session: session, source: source, layer: layer)
                    }
                    if hasSound, isVisual, let source, source.kind != .image {
                        SyncSection(session: session, source: source)
                    }
                    if isVisual {
                    InspectorSection(title: "Green screen") {
                        Toggle("Remove green background", isOn: Binding(get: { item.chromaKey != nil }, set: { on in
                            change(on ? "Remove green background" : "Keep green background") { $0.chromaKey = on ? .green : nil }
                        }))
                        .font(.system(size: 12))
                        if let key = item.chromaKey {
                            let range = rangeDraft ?? key.range
                            HStack {
                                Text("Strength").font(.system(size: 11))
                                Spacer()
                                Text("\(Int(range))°").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                            }
                            Slider(value: Binding(get: { range }, set: { rangeDraft = $0.rounded() }), in: 10...70) { editing in
                                if !editing, let r = rangeDraft {
                                    rangeDraft = nil
                                    change("Green screen strength") { $0.chromaKey?.range = r }
                                }
                            }
                            .controlSize(.small)
                            Text("More removes more shades of green; less keeps green things that aren't the screen.")
                                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    InspectorSection(title: "Size and position") {
                        let scale = scaleDraft ?? item.transform.scale
                        HStack {
                            Text("Size").font(.system(size: 11))
                            Spacer()
                            Text("\(Int((scale * 100).rounded()))% of the width").font(.system(size: 11))
                                .foregroundStyle(Color(Theme.secondaryLabel))
                        }
                        Slider(value: Binding(get: { scale }, set: { scaleDraft = $0 }), in: 0.1...1) { editing in
                            if !editing, let s = scaleDraft {
                                scaleDraft = nil
                                // Resize around the centre.
                                change("Resize") { item in
                                    let cx = item.transform.x + item.transform.scale / 2
                                    let cy = item.transform.y + item.transform.scale * heightPerWidth / 2
                                    item.transform = Transform(x: cx - s / 2, y: cy - s * heightPerWidth / 2, scale: s)
                                }
                            }
                        }
                        .controlSize(.small)
                        HStack(spacing: 6) {
                            Button("Full screen") { change("Full screen") { $0.transform = Transform(x: 0, y: 0, scale: 1) } }
                                .frame(maxWidth: .infinity)
                            Button("Centre") {
                                change("Centre") { item in
                                    let s = item.transform.scale
                                    item.transform.x = (1 - s) / 2
                                    item.transform.y = (1 - s * heightPerWidth) / 2
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        Text("Or drag it on the video.")
                            .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    }
                    }
                }
            }
        }
        .onChange(of: item.id) {
            scaleDraft = nil; rangeDraft = nil; volumeDraft = nil
            fadeInDraft = nil; fadeOutDraft = nil; duckDraft = nil
        }
    }

    /// The item's own sound level (AUD-001): 0–200% and mute.
    private var volumeSection: some View {
        let saved = item.volume ?? 1
        let volume = volumeDraft ?? saved
        return InspectorSection(title: "Volume") {
            HStack(spacing: 8) {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 44, alignment: .leading)
                Slider(value: Binding(get: { volume }, set: { volumeDraft = Self.snap($0) }), in: 0...Segment.maxVolume) { editing in
                    if !editing, let v = volumeDraft {
                        volumeDraft = nil
                        if v != saved { session.setItemVolume(item.id, v) }
                    }
                }
                .controlSize(.small)
                Button {
                    session.setItemVolume(item.id, saved == 0 ? 1 : 0)
                } label: {
                    Image(systemName: volume == 0 ? "speaker.slash" : "speaker.wave.2").frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(saved == 0 ? "Unmute" : "Mute")
            }
        }
    }

    /// Fade in from silence at the start, out to silence at the end. Also draggable on the
    /// timeline (the round handles at the top corners of a selected sound).
    private var fadeSection: some View {
        InspectorSection(title: "Fade") {
            fadeRow("In", value: fadeInDraft ?? item.fadeIn ?? 0, draft: $fadeInDraft) { v in
                change(v == 0 ? "Remove fade in" : "Fade in") { $0.fadeIn = v == 0 ? nil : v }
            }
            fadeRow("Out", value: fadeOutDraft ?? item.fadeOut ?? 0, draft: $fadeOutDraft) { v in
                change(v == 0 ? "Remove fade out" : "Fade out") { $0.fadeOut = v == 0 ? nil : v }
            }
        }
    }

    private func fadeRow(_ name: String, value: Double, draft: Binding<Double?>, save: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 11)).frame(width: 26, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { draft.wrappedValue = ($0 * 10).rounded() / 10 }),
                   in: 0...AudioEnvelope.maxFade) { editing in
                if !editing, let v = draft.wrappedValue {
                    draft.wrappedValue = nil
                    save(v)
                }
            }
            .controlSize(.small)
            Text(value == 0 ? "Off" : String(format: "%.1f s", value))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(Theme.secondaryLabel))
                .frame(width: 44, alignment: .trailing)
        }
    }

    /// Ducking: music turns down while someone speaks in the scenes, and back up in pauses.
    private var duckSection: some View {
        InspectorSection(title: "Lower under speech") {
            Toggle("Turn down while I'm talking", isOn: Binding(get: { item.duck != nil }, set: { on in
                change(on ? "Lower under speech" : "Don't lower under speech") { $0.duck = on ? AudioEnvelope.defaultDuck : nil }
            }))
            .font(.system(size: 12))
            if let saved = item.duck {
                let level = duckDraft ?? saved
                HStack(spacing: 8) {
                    Text("To").font(.system(size: 11)).frame(width: 26, alignment: .leading)
                    Slider(value: Binding(get: { level }, set: { duckDraft = ($0 * 20).rounded() / 20 }), in: 0...0.8) { editing in
                        if !editing, let v = duckDraft {
                            duckDraft = nil
                            if v != saved { change("Level under speech") { $0.duck = v } }
                        }
                    }
                    .controlSize(.small)
                    Text("\(Int((level * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(Theme.secondaryLabel))
                        .frame(width: 44, alignment: .trailing)
                }
                Text("Of its volume, while you speak. It comes back up in pauses longer than a second.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func change(_ label: String, _ body: (inout Item) -> Void) {
        var copy = item
        body(&copy)
        session.updateItem(copy, label: label)
    }
}
