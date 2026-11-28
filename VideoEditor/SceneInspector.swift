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

    private var segment: Segment { placed.segment }
    private var source: SourceMedia? { session.project.source(segment.source) }
    private var sceneNumber: Int { session.resolved.sceneStarts.filter { $0 <= placed.index }.count + 1 }
    private var sceneTime: TimeRange { session.resolved.sceneTime(of: placed.index) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    audioSection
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

    // MARK: Audio

    private var audioSection: some View {
        let saved = segment.volume ?? 1
        let volume = volumeDraft ?? saved
        return InspectorSection(title: "Audio") {
            HStack(spacing: 8) {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 44, alignment: .leading)
                Slider(value: Binding(get: { volume }, set: { volumeDraft = ($0 * 100).rounded() / 100 }), in: 0...1) { editing in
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
            Text("The recording's sound in this scene. Sounds and music on layers keep their own level.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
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

    /// The Ken Burns animation of the whole scene containing `segment` (nil = none).
    func setKenBurns(_ segment: SegmentID, _ kenBurns: KenBurns?) {
        perform(.setKenBurns(videoID, segment, kenBurns), label: kenBurns == nil ? "Remove Ken Burns" : "Ken Burns")
    }
}
