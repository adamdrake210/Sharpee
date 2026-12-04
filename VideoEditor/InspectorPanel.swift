import SwiftUI
import EditorCore

/// The inspector on the right (handoff §3.4). It shows only what the selected thing needs:
/// a title, captions, media or a scene each have their own inspector, built from the same
/// sections.
struct InspectorPanel: View {
    let session: EditorSession

    var body: some View {
        Group {
            if case .items(let ids, let scenes) = session.selection, ids.isEmpty, scenes.count == 1,
               let placed = session.sceneAtPlayhead, session.sceneStart(of: placed.segment.id) == scenes.first {
                // Just the scene that was clicked: its own inspector (zoom, volume…), as before.
                SceneInspector(session: session, placed: placed)
            } else if case .items(let ids, let scenes) = session.selection {
                MultiItemInspector(session: session, ids: ids, scenes: scenes)
            } else if let (item, layer) = session.selectedItem {
                switch item.content {
                case .title:
                    TitleInspector(session: session, item: item, layer: layer)
                case .captions:
                    CaptionInspector(session: session, item: item, layer: layer)
                case .media:
                    MediaInspector(session: session, item: item, layer: layer)
                default:
                    GenericItemInspector(session: session, item: item, layer: layer)
                }
            } else if let placed = session.sceneAtPlayhead {
                // No item selected: the scene under the playhead.
                SceneInspector(session: session, placed: placed)
            } else {
                NothingSelected()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(Theme.windowBackground))
    }
}

/// Header: a 28×28 tile in the layer colour with the type letter, the title, the subtitle
/// "Layer 4 · 02:13.4 – 02:16.6", and a ⋯ menu.
struct InspectorHeader: View {
    let session: EditorSession
    let item: Item
    let layer: Layer
    let title: String

    var body: some View {
        let colors = Theme.layer(layer.kind)
        let range = session.resolved.itemTimes[item.id] ?? TimeRange(0, 0)
        let number = (session.video.layers.filter { !$0.kind.isAudio }.firstIndex { $0.id == layer.id } ?? 0) + 2
        HStack(spacing: 10) {
            Text(Theme.letter(layer.kind))
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(colors.onSolid))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(colors.stroke)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text("Layer \(number) · \(Timecode.string(range.start, decimals: 1)) – \(Timecode.string(range.end, decimals: 1))")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
            Spacer()
            Menu {
                Button("Copy") { session.selection = .item(item.id); session.copyItems() }
                Button("Save as Combo…") { session.selection = .item(item.id); session.askToSaveCombo() }
                Divider()
                Button("Delete") { session.selection = .item(item.id); session.deleteSelection() }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// A titled inspector section with a rule below it.
struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(Theme.secondaryLabel))
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
    }
}

/// 3×3 grid of position presets (top-left … bottom-right).
struct PositionPresetGrid: View {
    let current: Transform
    let pick: (Double, Double) -> Void
    private let xs = [0.07, 0.35, 0.6], ys = [0.07, 0.45, 0.85]

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { col in
                        let active = abs(current.x - xs[col]) < 0.02 && abs(current.y - ys[row]) < 0.02
                        RoundedRectangle(cornerRadius: 2)
                            .fill(active ? Color(Theme.accent) : Color(Theme.fieldFill))
                            .frame(width: 16, height: 10)
                            .onTapGesture { pick(xs[col], ys[row]) }
                    }
                }
            }
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
        .accessibilityLabel("Position presets")
    }
}

/// A small labelled field showing a fraction as a percentage ("7%").
struct PercentField: View {
    let label: String
    let value: Double
    let commit: (Double) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onAppear { text = format(value) }
                .onChange(of: value) { text = format(value) }
                .onSubmit {
                    let digits = text.filter { "0123456789.-".contains($0) }
                    if let v = Double(digits) { commit(v / 100) } else { text = format(value) }
                }
        }
    }

    private func format(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

/// Inspector for items whose own inspector isn't designed yet.
struct GenericItemInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer
    var body: some View {
        VStack(spacing: 0) {
            InspectorHeader(session: session, item: item, layer: layer, title: layer.kind.rawValue.capitalized)
            InspectorSection(title: "Item") {
                Text(item.label).font(.system(size: 12))
                Text("This inspector isn't designed yet.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

struct NothingSelected: View {
    var body: some View {
        VStack(spacing: 6) {
            Spacer()
            Text("Nothing selected").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            Text("Select a title, caption or clip to see its settings.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
        }
        .padding()
    }
}
