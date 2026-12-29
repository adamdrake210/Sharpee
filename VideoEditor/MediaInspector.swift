import SwiftUI
import EditorCore

/// Inspector for a video or image on a layer (OVL-001, OVL-005, OVL-006): green-screen
/// removal (FX-003), size and position. Every change is one undoable edit.
struct MediaInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer

    /// The slider values while dragging (saved on release).

    /// Pictures get green screen and size; sounds only a level.
    private var isVisual: Bool { !layer.kind.isAudio && source?.kind != .audio }
    private var hasSound: Bool { source?.kind != .image && item.animation == nil }
    /// An AI animation: its own section; no blur, Ken Burns or green screen.
    private var isAnimation: Bool { item.animation != nil }

    private var source: SourceMedia? {
        if case .media(let id, _) = item.content { return session.project.source(id) }
        return nil
    }
    /// Height ÷ width of the picture, as a fraction of the frame (for centring).
    private var heightPerWidth: Double {
        let canvas = session.video.canvas
        return item.shownAspect(picture: session.pictureAspect(item)) * Double(canvas.width) / Double(canvas.height)
    }

    var body: some View {
        VStack(spacing: 0) {
            InspectorHeader(session: session, item: item, layer: layer, title: source?.name ?? "Media")
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    if item.animation != nil { AnimationSection(session: session, item: item) }
                    // A searched image: who made it and its licence (OVL-009), and the credits copy.
                    if let credit = source?.credit { CreditSection(session: session, credit: credit) }
                    if let source, case .recorded = source.location {
                        RecordingPlacementSection(session: session, source: source, isScene: false, item: item)
                    }
                    if hasSound { volumeSection; fadeSection; duckSection }
                    // Voice Clean-up for a voiceover (or any recorded sound; not library music).
                    if hasSound, let source, !MediaLibrary.contains(source.location.path) {
                        VoiceSection(session: session, source: source, layer: layer)
                    }
                    if hasSound, isVisual, let source, source.kind != .image {
                        SyncSection(session: session, source: source)
                    }
                    // A camera over a screen recording: bubble, circle, full frame… (REC-006).
                    if isVisual, session.canUseLayout(item) { LayoutSection(session: session, item: item) }
                    if isVisual, !isAnimation, source?.kind.canBlurBackground == true { blurSection }
                    if isVisual, !isAnimation { kenBurnsSection }
                    if isVisual, !isAnimation {
                    InspectorSection(title: "Green screen") {
                        Toggle("Remove green background", isOn: Binding(get: { item.chromaKey != nil }, set: { on in
                            change(on ? "Remove green background" : "Keep green background") { $0.chromaKey = on ? .green : nil }
                        }))
                        .font(.system(size: 12))
                        if let key = item.chromaKey {
                            DraftSlider(saved: key.range, in: 10...70, round: { $0.rounded() }) { r in
                                change("Green screen strength") { $0.chromaKey?.range = r }
                            } content: { range, slider in
                                HStack {
                                    Text("Strength").font(.system(size: 11))
                                    Spacer()
                                    Text("\(Int(range))°").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                                }
                                slider
                            }
                            Text("More removes more shades of green; less keeps green things that aren't the screen.")
                                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    InspectorSection(title: "Size and position") {
                        DraftSlider(saved: item.transform.scale, in: 0.1...1) { s in
                            // Resize around the centre.
                            change("Resize") { item in
                                let cx = item.transform.x + item.transform.scale / 2
                                let cy = item.transform.y + item.transform.scale * heightPerWidth / 2
                                item.transform = Transform(x: cx - s / 2, y: cy - s * heightPerWidth / 2, scale: s)
                            }
                        } content: { scale, slider in
                            HStack {
                                Text("Size").font(.system(size: 11))
                                Spacer()
                                Text("\(Int((scale * 100).rounded()))% of the width").font(.system(size: 11))
                                    .foregroundStyle(Color(Theme.secondaryLabel))
                            }
                            slider
                        }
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
    }

    /// The item's own sound level (AUD-001): 0–200% and mute.
    private var volumeSection: some View {
        InspectorSection(title: "Volume") {
            VolumeRow(saved: item.volume ?? 1) { session.setItemVolume(item.id, $0) }
        }
    }

    /// Fade in from silence at the start, out to silence at the end. Also draggable on the
    /// timeline (the round handles at the top corners of a selected sound).
    private var fadeSection: some View {
        InspectorSection(title: "Fade") {
            fadeRow("In", saved: item.fadeIn ?? 0) { v in
                change(v == 0 ? "Remove fade in" : "Fade in") { $0.fadeIn = v == 0 ? nil : v }
            }
            fadeRow("Out", saved: item.fadeOut ?? 0) { v in
                change(v == 0 ? "Remove fade out" : "Fade out") { $0.fadeOut = v == 0 ? nil : v }
            }
        }
    }

    private func fadeRow(_ name: String, saved: Double, save: @escaping (Double) -> Void) -> some View {
        DraftSlider(saved: saved, in: 0...AudioEnvelope.maxFade, round: { roundTo($0, step: 0.1) }, commit: save) { value, slider in
            HStack(spacing: 8) {
                Text(name).font(.system(size: 11)).frame(width: 26, alignment: .leading)
                slider
                Text(value == 0 ? "Off" : String(format: "%.1f s", value))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .frame(width: 44, alignment: .trailing)
            }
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
                DraftSlider(saved: saved, in: 0...0.8, round: { roundTo($0, step: 0.05) }) { v in
                    change("Level under speech") { $0.duck = v }
                } content: { level, slider in
                    HStack(spacing: 8) {
                        Text("To").font(.system(size: 11)).frame(width: 26, alignment: .leading)
                        slider
                        Text("\(Int((level * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color(Theme.secondaryLabel))
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Text("Of its volume, while you speak. It comes back up in pauses longer than a second.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Background blur (FX-001)


    /// Blur behind the person in a camera video on a layer (like a scene's), e.g. a take
    /// recorded along to the scenes. It stays locked to its take.
    private var blurSection: some View {
        let blur = item.blur
        let radius = blur?.radius ?? Blur.defaultRadius
        let others = session.otherPieces(of: item)
        return InspectorSection(title: "Background blur") {
            Toggle("Blur the background", isOn: Binding(get: { blur != nil }, set: { on in
                change(on ? "Blur background" : "Remove background blur") { $0.blur = on ? Blur(radius: radius) : nil }
            }))
            .font(.system(size: 12))
            .help("Keeps you sharp and blurs what's behind you, in this video")
            if let blur {
                BlurStrengthRow(saved: blur.radius) { r in change("Blur strength") { $0.blur = Blur(radius: r) } }
            }
            if !others.isEmpty {
                HStack(spacing: 6) {
                    Text("Every piece of it").font(.system(size: 11))
                    Spacer()
                    Button("Same for all") {
                        session.setBlur(blur, onEveryPieceOf: item)
                    }
                    .disabled(others.allSatisfy { $0.blur == blur })
                    .help("Give all \(others.count + 1) pieces of this recording on the timeline the same blur")
                }
                .controlSize(.small)
            }
        }
    }

    /// Ken Burns (FX-004) inside the item's box, over the time it shows, as for a scene.
    private var kenBurnsSection: some View {
        InspectorSection(title: "Animation") {
            HStack {
                Text("Ken Burns").font(.system(size: 12))
                Spacer()
                Picker("", selection: Binding(get: { item.kenBurns?.kind }, set: { kind in
                    // Changing the kind keeps the amount.
                    change(kind == nil ? "Remove Ken Burns" : "Ken Burns") { $0.kenBurns = kind.map { KenBurns(kind: $0, amount: item.kenBurns?.amount ?? 1.2) } }
                })) {
                    Text("None").tag(KenBurns.Kind?.none)
                    ForEach(KenBurns.Kind.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            if let kb = item.kenBurns {
                DraftSlider(saved: kb.amount, in: KenBurns.amounts, round: { roundTo($0, step: 0.01) }) { amount in
                    change("Ken Burns zoom") { $0.kenBurns?.amount = amount }
                } content: { amount, slider in
                    HStack {
                        Text("Zoom").font(.system(size: 11))
                        Spacer()
                        Text("\(Int((amount * 100).rounded()))%").font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    }
                    slider
                }
                Text("A slow \(kb.kind.name.lowercased()) inside its box, from when it appears to when it goes. "
                     + (kb.kind == .zoomIn || kb.kind == .zoomOut ? "Zoom is how far in it goes."
                                                                   : "Pans happen zoomed in, so there's room to move."))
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

/// The credit of an image found with image search, and a button to copy every image credit
/// for the YouTube description (TXT-008; also in Transcript ▸ Copy).
private struct CreditSection: View {
    let session: EditorSession
    let credit: ImageCredit

    var body: some View {
        InspectorSection(title: "Credit") {
            VStack(alignment: .leading, spacing: 6) {
                Text("“\(credit.title.isEmpty ? "Untitled" : credit.title)”" + (credit.creator.map { " by \($0)" } ?? ""))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(credit.licenseName).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    if let page = credit.pageURL.flatMap(URL.init(string:)) {
                        Link(credit.provider == "jamendo" || credit.provider == "freesound" ? "Sound page" : "Image page",
                             destination: page).font(.system(size: 11))
                    }
                }
                if credit.needsCredit {
                    Button("Copy All Credits (\(session.imageCredits.count))") { session.copyImageCredits() }
                        .controlSize(.small)
                    Text("For the YouTube description: every searched image, song and sound in this video, in order.")
                        .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No credit needed for this licence.")
                        .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
