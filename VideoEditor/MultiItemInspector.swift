import SwiftUI
import EditorCore

/// The inspector when several layer items are selected (⇧- or ⌘-click): what's selected,
/// and what can be done with all of them at once (QUICK-001). Click one to edit just it.
struct MultiItemInspector: View {
    let session: EditorSession
    let ids: Set<ItemID>

    /// The selected items with their layers, in timeline order.
    private var items: [(item: Item, layer: Layer, time: TimeRange)] {
        session.video.layers.flatMap { layer in
            layer.items.filter { ids.contains($0.id) }.map { item in
                (item, layer, session.resolved.itemTimes[item.id] ?? TimeRange(0, 0))
            }
        }
        .sorted { $0.time.start < $1.time.start }
    }

    var body: some View {
        let items = self.items
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(items.count) items selected").font(.system(size: 13, weight: .semibold))
                    if let first = items.map(\.time.start).min(), let last = items.map(\.time.end).max() {
                        Text("\(Timecode.string(first, decimals: 1)) – \(Timecode.string(last, decimals: 1))")
                            .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Divider()

                InspectorSection(title: "Selected") {
                    ForEach(items, id: \.item.id) { entry in
                        Button { session.selection = .item(entry.item.id) } label: {
                            HStack(spacing: 8) {
                                let colors = Theme.layer(entry.layer.kind)
                                Text(Theme.letter(entry.layer.kind))
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color(colors.onSolid))
                                    .frame(width: 18, height: 18)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(colors.stroke)))
                                Text(TimelineData.label(for: entry.item, project: session.project)).lineLimit(1)
                                Spacer()
                                Text(Timecode.string(entry.time.start, decimals: 1))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Color(Theme.secondaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Select only this item")
                    }
                }

                InspectorSection(title: "Copy and paste") {
                    HStack {
                        Button("Copy") { session.copyItems() }
                            .help("Copy these items (⌘C). Move the playhead and press ⌘V to paste them there, as often as you like.")
                        Button("Delete") { session.deleteSelection() }
                    }
                    Button("Save as Combo…") { session.askToSaveCombo() }
                        .help("Save these items in the library, to insert in any project with ; or ⌃1…⌃9 (⌘⇧S)")
                    Text("⌘V pastes the copied items at the playhead, keeping the timing between them. Drag one of them on the timeline to move them all.")
                        .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
