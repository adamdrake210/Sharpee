import SwiftUI
import EditorCore

/// Inspector ▸ Animation (ANIM-003), for an AI animation on a layer: what it was asked to show,
/// "Change it…" (the AI edits its own page), Regenerate (a fresh attempt), and its placement and
/// style (made again for them). Each change is one undo step; the cost shows before and after.
struct AnimationSection: View {
    let session: EditorSession
    let item: Item
    @State private var change = ""
    @State private var working = false

    private var info: AnimationInfo? { item.animation }
    private var busy: Bool { working }

    var body: some View {
        if let info {
            InspectorSection(title: "Animation") {
                Text(info.request).font(.system(size: 12)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Change it…", text: $change, prompt: Text("Change it… e.g. thicker lines, slower"), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit { send(change: change) }
                HStack {
                    Button("Change") { send(change: change) }
                        .disabled(busy || change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Regenerate") { send(change: nil) }
                        .disabled(busy)
                        .help("A fresh attempt at the same request")
                    if busy { ProgressView().controlSize(.small) }
                }
                if let versions = info.versions, versions.count > 1 {
                    // Switching is free (all of them were made); a change applies to the one showing.
                    Picker("Version", selection: Binding(get: { info.currentVersion ?? 0 },
                                                         set: { session.useAnimationVersion(item.id, $0) })) {
                        ForEach(versions.indices, id: \.self) { Text("\($0 + 1)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(busy)
                }
                Picker("Placement", selection: Binding(get: { info.placement }, set: { p in remake(placement: p) })) {
                    ForEach(AnimationPlacement.allCases.filter { $0.fits(session.video.canvas) }) { Text($0.name).tag($0) }
                }
                .disabled(busy)
                Picker("Style", selection: Binding(get: { info.style }, set: { name in
                    if let style = AnimationStyleStore.shared.style(named: name) { remake(style: style) }
                })) {
                    let names = AnimationStyleStore.shared.styles.map(\.name)
                    ForEach(names.contains(info.style) ? names : [info.style] + names, id: \.self) { Text($0).tag($0) }
                }
                .disabled(busy)
                Text(costLine(info)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
        }
    }

    private func costLine(_ info: AnimationInfo) -> String {
        var parts: [String] = []
        if info.cost > 0 { parts.append(String(format: "Made for $%.2f.", info.cost)) }
        if let estimate = session.animationCostEstimate() { parts.append("A change costs \(estimate).") }
        parts.append("Changing the placement or style makes it again.")
        return parts.joined(separator: " ")
    }

    private func send(change text: String?) {
        let note = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let note, note.isEmpty { return }
        run { try await session.remakeAnimation(item.id, change: note) }
        change = ""
    }

    private func remake(placement: AnimationPlacement? = nil, style: AnimationStyle? = nil) {
        run { try await session.remakeAnimation(item.id, placement: placement, style: style) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> ItemID) {
        working = true
        session.startJob {
            do { _ = try await work() }
            catch is CancellationError {}
            catch { session.lastError = error.localizedDescription }
            working = false
        }
    }
}
