import SwiftUI
import EditorCore

/// The inspector when several things are selected (⇧- or ⌘-click): layer items and whole
/// scenes. Lists them, and what can be done with all of them at once (QUICK-001, FLOW-001).
/// Click an item to edit just it, or a scene to see its properties.
struct MultiItemInspector: View {
    let session: EditorSession
    let ids: Set<ItemID>
    var scenes: Set<SegmentID> = []

    /// One row of the list.
    private struct Entry: Identifiable {
        let id: String
        let letter: String
        let colors: Theme.LayerColors?
        let label: String
        let time: TimeRange
        let select: () -> Void
    }

    /// The selected scenes and items, in timeline order.
    private var entries: [Entry] {
        var list: [Entry] = []
        for id in scenes {
            guard let i = session.video.spine.firstIndex(where: { $0.id == id }) else { continue }
            let time = session.resolved.sceneTime(of: i)
            let name = session.project.source(session.video.spine[i].source).map { $0.isBlank ? "Blank" : $0.name } ?? "Scene"
            list.append(Entry(id: "s\(id)", letter: "S", colors: nil, label: "Scene · \(name)", time: time) {
                session.selection = .none
                session.seek(to: time.start + 0.01)            // the scene inspector shows it
            })
        }
        for layer in session.video.layers {
            for item in layer.items where ids.contains(item.id) {
                list.append(Entry(id: "i\(item.id)", letter: Theme.letter(layer.kind), colors: Theme.layer(layer.kind),
                                  label: TimelineData.label(for: item, project: session.project),
                                  time: session.resolved.itemTimes[item.id] ?? TimeRange(0, 0)) {
                    session.selection = .item(item.id)
                })
            }
        }
        return list.sorted { $0.time.start < $1.time.start }
    }

    var body: some View {
        let entries = self.entries
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(entries.count) items selected").font(.system(size: 13, weight: .semibold))
                    if let first = entries.map(\.time.start).min(), let last = entries.map(\.time.end).max() {
                        Text("\(Timecode.string(first, decimals: 1)) – \(Timecode.string(last, decimals: 1))")
                            .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Divider()

                InspectorSection(title: "Selected") {
                    ForEach(entries) { entry in
                        Button(action: entry.select) {
                            HStack(spacing: 8) {
                                Text(entry.letter)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(entry.colors.map { Color($0.onSolid) } ?? .primary)
                                    .frame(width: 18, height: 18)
                                    .background(RoundedRectangle(cornerRadius: 4)
                                        .fill(entry.colors.map { Color($0.stroke) } ?? Color(Theme.clipBackground)))
                                Text(entry.label).lineLimit(1)
                                Spacer()
                                Text(Timecode.string(entry.time.start, decimals: 1))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Color(Theme.secondaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Select only this")
                    }
                }

                InspectorSection(title: "Copy and paste") {
                    HStack {
                        Button("Copy") { session.copyItems() }
                            .help("Copy these (⌘C). Move the playhead and press ⌘V to paste them there, as often as you like.")
                        Button("Delete") { session.deleteSelection() }
                    }
                    Button("Save as Combo…") { session.askToSaveCombo() }
                        .help("Save these in the library, to insert in any project with ; or ⌃1…⌃9 (⌘⇧S)")
                    Text(scenes.isEmpty
                         ? "⌘V pastes the copied items at the playhead, keeping the timing between them. Drag one of them on the timeline to move them all."
                         : "Scenes are pasted as new scenes, at the scene boundary nearest the playhead (or splitting the scene there), with their transitions. Items keep their timing.")
                        .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
