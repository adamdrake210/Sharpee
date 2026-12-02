import SwiftUI
import EditorCore

/// Scene volume (AUD-001) and Ken Burns (FX-004).
/// Properties of the scene under the playhead, shown when no layer item is selected (as
/// Descript's "Current scene" properties): its sound level and its Ken Burns animation.
/// Every change applies to the whole scene and is one undoable edit.
struct SceneInspector: View {
    let session: EditorSession
    let placed: ResolvedVideo.PlacedSegment

    /// Slider values while dragging (saved on release).
    @State private var volumeDraft: Double?
    @State private var amountDraft: Double?
    @State private var zoomDraft: Double?
    @State private var easeDraft: Double?
    @State private var blurDraft: Double?

    private var segment: Segment { placed.segment }
    private var source: SourceMedia? { session.project.source(segment.source) }
    private var sceneNumber: Int { session.resolved.sceneStarts.filter { $0 <= placed.index }.count + 1 }
    private var sceneTime: TimeRange { session.resolved.sceneTime(of: placed.index) }

    /// Slider values in whole percent, sticking at 100% when close to it.
    static func snap(_ v: Double) -> Double {
        let r = (v * 100).rounded() / 100
        return abs(r - 1) < 0.04 ? 1 : r
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    if session.video.canvas.isVertical, source.map(session.hasRoomToCrop) ?? true { FramingSection(session: session, placed: placed) }
                    if let source, case .recorded = source.location {
                        RecordingPlacementSection(session: session, source: source, isScene: true)
                    }
                    zoomSection
                    if let source, source.kind.canBlurBackground { blurSection }
                    audioSection
                    if let source, !source.isBlank, source.kind != .image { VoiceSection(session: session, source: source) }
                    if let source, !source.isBlank, source.kind != .image, source.kind != .audio {
                        SyncSection(session: session, source: source)
                    }
                    animationSection
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6).fill(Color(Theme.accent))
                .frame(width: 28, height: 28)
                .overlay(Image(systemName: "film").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 2) {
                Text("Scene \(sceneNumber)").font(.system(size: 13, weight: .semibold))
                Text("\(source?.isBlank == true ? "Blank scene" : source?.name ?? "") · "
                     + "\(Timecode.string(sceneTime.start, decimals: 1)) – \(Timecode.string(sceneTime.end, decimals: 1))")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            Spacer()
        }
        .padding(14)
    }

    // MARK: Background blur (FX-001)

    /// Blur behind the person: on this scene, with a strength, and for every scene at once.
    private var blurSection: some View {
        let blur = segment.blur
        let radius = blurDraft ?? blur?.radius ?? Blur.defaultRadius
        // Scenes the "all scenes" buttons would change (those with a person-type recording).
        let blurrable = session.video.spine.filter { session.project.source($0.source)?.kind.canBlurBackground == true }
        return InspectorSection(title: "Background blur") {
            Toggle("Blur this scene's background", isOn: Binding(get: { blur != nil }, set: { on in
                session.setSceneBlur(segment.id, on ? Blur(radius: radius) : nil)
            }))
            .font(.system(size: 12))
            .help("Keeps you sharp and blurs what's behind you, for this scene only")
            if let blur {
                HStack(spacing: 8) {
                    Text("Strength").font(.system(size: 11))
                    Slider(value: Binding(get: { radius }, set: { blurDraft = $0.rounded() }), in: Blur.radii) { editing in
                        if !editing, let r = blurDraft {
                            blurDraft = nil
                            if r != blur.radius { session.setSceneBlur(segment.id, Blur(radius: r)) }
                        }
                    }
                    .controlSize(.small)
                    Text("\(Int(radius))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(Theme.secondaryLabel))
                        .frame(width: 24, alignment: .trailing)
                }
            }
            HStack(spacing: 6) {
                Text("All scenes").font(.system(size: 11))
                Spacer()
                Button("Blur All") { session.setAllScenesBlur(Blur(radius: radius)) }
                    .disabled(blurrable.allSatisfy { $0.blur?.radius == radius })
                    .help("Blur the background of every camera scene in this video, at this strength")
                Button("Remove All") { session.setAllScenesBlur(nil) }
                    .disabled(session.video.spine.allSatisfy { $0.blur == nil })
                    .help("Take the blur off every scene")
            }
            .controlSize(.small)
        }
    }

    // MARK: Zoom (QUICK-006)

    private var zoomSection: some View {
        InspectorSection(title: "Zoom") {
            HStack {
                Text("Zoom").font(.system(size: 12))
                Spacer()
                Picker("", selection: Binding(get: { segment.zoom.map { z in Zoom.presets.first { abs($0 - z.amount) < 0.001 } ?? -1 } },
                                              set: { amount in
                    guard let amount else { session.setSceneZoom(segment.id, nil); return }
                    guard amount > 0 else { return }
                    var z = segment.zoom ?? EditorSession.defaultZoom
                    z.amount = amount
                    session.setSceneZoom(segment.id, z)
                })) {
                    Text("None").tag(Double?.none)
                    ForEach(Zoom.presets, id: \.self) { Text(EditorSession.zoomName($0)).tag(Optional($0)) }
                    if let z = segment.zoom, !Zoom.presets.contains(where: { abs($0 - z.amount) < 0.001 }) {
                        Text("\(EditorSession.zoomName(z.amount)) (custom)").tag(Optional(-1.0))
                    }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            if let z = segment.zoom {
                let amount = zoomDraft ?? z.amount
                let ease = easeDraft ?? z.easeSeconds
                HStack {
                    Text("Amount").font(.system(size: 11))
                    Spacer()
                    Text(EditorSession.zoomName(amount)).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
                Slider(value: Binding(get: { amount }, set: { zoomDraft = ($0 * 100).rounded() / 100 }), in: Zoom.amounts) { editing in
                    if !editing, let a = zoomDraft {
                        zoomDraft = nil
                        if a != z.amount { var n = z; n.amount = a; session.setSceneZoom(segment.id, n) }
                    }
                }
                .controlSize(.small)
                HStack {
                    Text("Ease in").font(.system(size: 11))
                    Spacer()
                    Text(ease == 0 ? "Punch-in" : String(format: "%.1f s", ease))
                        .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
                Slider(value: Binding(get: { ease }, set: { easeDraft = ($0 * 10).rounded() / 10 }), in: Zoom.eases) { editing in
                    if !editing, let e = easeDraft {
                        easeDraft = nil
                        if e != z.easeSeconds { var n = z; n.easeSeconds = e; session.setSceneZoom(segment.id, n) }
                    }
                }
                .controlSize(.small)
            }
            Text("Z zooms the scene under the playhead (\(EditorSession.zoomName(EditorSession.defaultZoom.amount)), "
                 + "change the default in Settings). Right-click a scene on the timeline for other amounts.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Audio

    private var audioSection: some View {
        let saved = segment.volume ?? 1
        let volume = volumeDraft ?? saved
        return InspectorSection(title: "Audio") {
            HStack(spacing: 8) {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 44, alignment: .leading)
                Slider(value: Binding(get: { volume }, set: { volumeDraft = Self.snap($0) }), in: 0...Segment.maxVolume) { editing in
                    if !editing, let v = volumeDraft {
                        volumeDraft = nil
                        if v != saved { session.setSceneVolume(segment.id, v) }
                    }
                }
                .controlSize(.small)
                // Mute / unmute (unmuting goes back to 100%).
                Button {
                    session.setSceneVolume(segment.id, saved == 0 ? 1 : 0)
                } label: {
                    Image(systemName: volume == 0 ? "speaker.slash" : "speaker.wave.2")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(saved == 0 ? "Unmute this scene" : "Mute this scene")
            }
            let pieces = session.video.scene(containing: placed.index).map { session.video.spine[$0].volume }
            if Set(pieces.map { $0 ?? 1 }).count > 1 {
                Text("Parts of this scene have their own level (shown on the timeline). Moving this slider sets the whole scene.")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The recording's sound in this scene. Sounds and music on layers keep their own level.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            if session.resolved.sceneStarts.count > 0 {
                HStack(spacing: 6) {
                    Button("Even Out All Scenes") { session.evenOutScenes() }
                        .disabled(session.levellingScenes)
                        .help("Sets each scene's volume so all scenes are about as loud as each other")
                    if session.levellingScenes { ProgressView().controlSize(.small); Text("Measuring…").font(.system(size: 11)) }
                }
            }
        }
    }

    // MARK: Animation

    private var animationSection: some View {
        InspectorSection(title: "Animation") {
            HStack {
                Text("Ken Burns").font(.system(size: 12))
                Spacer()
                Picker("", selection: Binding(get: { segment.kenBurns?.kind }, set: { kind in
                    // Changing the kind keeps the amount.
                    session.setKenBurns(segment.id, kind.map { KenBurns(kind: $0, amount: segment.kenBurns?.amount ?? 1.2) })
                })) {
                    Text("None").tag(KenBurns.Kind?.none)
                    ForEach(KenBurns.Kind.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            if let kb = segment.kenBurns {
                let amount = amountDraft ?? kb.amount
                HStack {
                    Text("Zoom").font(.system(size: 11))
                    Spacer()
                    Text("\(Int((amount * 100).rounded()))%").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
                Slider(value: Binding(get: { amount }, set: { amountDraft = ($0 * 100).rounded() / 100 }),
                       in: KenBurns.amounts) { editing in
                    if !editing, let a = amountDraft {
                        amountDraft = nil
                        if a != kb.amount { session.setKenBurns(segment.id, KenBurns(kind: kb.kind, amount: a)) }
                    }
                }
                .controlSize(.small)
                Text("A slow \(kb.kind.name.lowercased()) across the whole scene (\(String(format: "%.1f s", sceneTime.duration))). "
                     + (kb.kind == .zoomIn || kb.kind == .zoomOut ? "Zoom is how far in it goes."
                                                                   : "Pans happen zoomed in, so there's room to move."))
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension EditorSession {
    /// The scene under the playhead (the last scene when the playhead is at the very end).
    var sceneAtPlayhead: ResolvedVideo.PlacedSegment? {
        resolved.segment(at: playhead) ?? resolved.segments.last
    }

    /// The sound level of the whole scene containing `segment` (0…1).
    func setSceneVolume(_ segment: SegmentID, _ volume: Double) {
        perform(.setSceneVolume(videoID, segment, volume),
                label: volume == 0 ? "Mute scene" : "Scene volume \(Int((volume * 100).rounded()))%")
    }

    /// Background blur (FX-001) on the scene containing `segment` (nil = none). One undoable edit.
    func setSceneBlur(_ segment: SegmentID, _ blur: Blur?) {
        perform(.setSceneBlur(videoID, segment, blur), label: blur == nil ? "Remove background blur" : "Blur background")
    }

    /// Background blur on every camera scene (nil = take it off every scene). One undoable edit.
    func setAllScenesBlur(_ blur: Blur?) {
        perform(.setAllScenesBlur(videoID, blur), label: blur == nil ? "Remove blur from all scenes" : "Blur all scenes")
    }

    /// The Ken Burns animation of the whole scene containing `segment` (nil = none).
    func setKenBurns(_ segment: SegmentID, _ kenBurns: KenBurns?) {
        perform(.setKenBurns(videoID, segment, kenBurns), label: kenBurns == nil ? "Remove Ken Burns" : "Ken Burns")
    }
}


/// A vertical Short's framing (SHORT-004): the crop follows the speaker's face, or sits where
/// it's set by hand for this scene (or drag the picture sideways in the preview).
struct FramingSection: View {
    let session: EditorSession
    let placed: ResolvedVideo.PlacedSegment
    /// While the slider moves; saved when it's let go.
    @State private var dragging: Double?

    var body: some View {
        let manual = placed.segment.cropX
        let finding = session.findingFaces[placed.segment.source]
        InspectorSection(title: "Framing") {
            Toggle("Follow the speaker's face", isOn: Binding(get: { session.video.followsFace },
                                                             set: { session.setFollowFace($0) }))
                .font(.system(size: 12))
            if let finding {
                HStack {
                    ProgressView(value: finding).controlSize(.small)
                    Text("Finding the speaker…").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
            HStack {
                Text("This scene").font(.system(size: 12))
                Slider(value: Binding(get: { dragging ?? manual ?? 0.5 }, set: { dragging = $0 }), in: 0...1) { editing in
                    if !editing, let x = dragging { session.setSceneCrop(placed.segment.id, x); dragging = nil }
                }
                .controlSize(.small)
            }
            HStack {
                Text(manual == nil ? (session.video.followsFace ? "Following the face" : "Centred")
                                   : "Set by hand")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                Spacer()
                if manual != nil {
                    Button(session.video.followsFace ? "Follow Face" : "Centre") { session.setSceneCrop(placed.segment.id, nil) }
                        .controlSize(.small)
                }
            }
            Text("Move the slider (or drag the picture sideways in the preview) to choose what this scene shows.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}


/// A recording made in the app (REC-005): switch it between the scene and a layer, in case the
/// wrong one was picked before recording.
struct RecordingPlacementSection: View {
    let session: EditorSession
    let source: SourceMedia
    let isScene: Bool
    /// The layer item, when it's a layer.
    var item: Item? = nil

    var body: some View {
        if let item, item.speechSync != nil, !TimelineData.isSpeechLocked(item),
           let take = item.speechSync?.first.flatMap({ session.project.source($0.source) }) {
            // A take's camera or computer sound, locked to the take (TakeCompanions.swift).
            InspectorSection(title: "Part of \(take.name.replacingOccurrences(of: " screen", with: ""))") {
                Text("Recorded together with “\(take.name)”, so it stays with it: wherever that footage is moved, cut or restored, this plays the matching moment with it.")
                    .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel)).fixedSize(horizontal: false, vertical: true)
                Button("Unlock from Take") { session.unlockFromSpeech(item) }
                    .help("Make it an ordinary layer you can move and trim (it won't follow the take any more)")
            }
        } else if let item, item.speechSync != nil {
            // Recorded along to playback (REC-010).
            InspectorSection(title: "Locked to speech") {
                Text("Recorded while the video played, so it stays with those words: cutting or restoring words under it cuts or restores the matching screen footage.")
                    .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel)).fixedSize(horizontal: false, vertical: true)
                Button("Unlock from Speech") { session.unlockFromSpeech(item) }
                    .help("Make it an ordinary layer you can move and trim (it won't follow edits under it any more)")
            }
        } else {
            placement
        }
    }

    private var placement: some View {
        InspectorSection(title: "Recording") {
            Text(isScene ? "Recorded in the app, in the scene." : "Recorded in the app, as a layer.")
                .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
            Button(isScene ? "Make It a Layer" : "Put It into the Scene") { session.switchRecordingPlacement(source.id) }
                .help(isScene ? "Take it out of the video and lay it over the same moment instead (the video gets shorter again)"
                              : "Insert it into the video where it starts (the rest moves later)")
        }
    }
}

/// Studio Sound and the compressor (AUD-002/003), for a scene's recording or a sound on a layer
/// (e.g. a voiceover). They belong to the recording, so they apply wherever it's used.
struct VoiceSection: View {
    let session: EditorSession
    let source: SourceMedia
    /// The layer the sound is on (for a voiceover): its other takes can get the same settings.
    var layer: Layer? = nil
    /// The strength while dragging (saved on release).
    @State private var strengthDraft: Double?

    var body: some View {
        let cleanup = source.voice ?? VoiceCleanup()
        let strength = strengthDraft ?? cleanup.studioSound
        return InspectorSection(title: "Voice") {
            Toggle("Studio Sound", isOn: Binding(get: { cleanup.studioSound > 0 }, set: { on in
                var c = cleanup
                c.studioSound = on ? VoiceCleanup.defaultStrength : 0
                session.setVoiceCleanup(source.id, c)
            }))
            .font(.system(size: 12))
            .help("Removes background noise and room echo, keeping your voice")
            if cleanup.studioSound > 0 {
                HStack(spacing: 8) {
                    Text("Strength").font(.system(size: 11))
                    Slider(value: Binding(get: { strength }, set: { strengthDraft = max(0.1, ($0 * 10).rounded() / 10) }),
                           in: 0.1...1) { editing in
                        if !editing, let v = strengthDraft {
                            strengthDraft = nil
                            var c = cleanup
                            c.studioSound = v
                            if c != cleanup { session.setVoiceCleanup(source.id, c) }
                        }
                    }
                    .controlSize(.small)
                    Text("\(Int((strength * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(Theme.secondaryLabel))
                        .frame(width: 36, alignment: .trailing)
                }
            }
            Toggle("Even out loud and quiet words", isOn: Binding(get: { cleanup.compress }, set: { on in
                var c = cleanup
                c.compress = on
                session.setVoiceCleanup(source.id, c)
            }))
            .font(.system(size: 12))
            .help("A compressor: quiet words come up, loud ones go down")
            if let p = session.cleaningVoice[source.id] {
                HStack(spacing: 6) {
                    ProgressView(value: p).controlSize(.small)
                    Text("Preparing… \(Int(p * 100))%").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
            Text("Applies to \(source.name) wherever it's used. Lower strength keeps a little of the room, which can sound more natural.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            let others = otherTakes
            if !others.isEmpty, others.contains(where: { ($0.voice ?? VoiceCleanup()) != cleanup }) {
                Button("Same for All \(others.count + 1) Takes on \(layer?.name ?? "This Layer")") {
                    session.perform(others.map { .setVoiceCleanup($0.id, cleanup) }, label: "Voice settings for all takes")
                }
                .controlSize(.small)
                .help("Give every recording on this layer (e.g. each voiceover take) these Voice settings")
            }
        }
    }

    /// The other recordings on the same layer (e.g. a voiceover recorded in several takes).
    private var otherTakes: [SourceMedia] {
        guard let layer else { return [] }
        var seen: Set<SourceID> = [source.id]
        return layer.items.compactMap { item in
            guard case .media(let id, _) = item.content, seen.insert(id).inserted,
                  let s = session.project.source(id), s.kind != .image, !MediaLibrary.contains(s.location.path) else { return nil }
            return s
        }
    }
}
