import SwiftUI
import EditorCore

/// The inspector on the right (handoff §3.4). It shows only what the selected thing needs.
/// The title inspector is fully designed; the other variants (caption, image, screen layer,
/// segment look, layout) follow the same section pattern and aren't designed yet.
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

struct TitleInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer
    @State private var textDraft = ""
    @State private var editingItem: ItemID?
    /// The box width slider's value while dragging (saved on release).
    @State private var widthDraft: Double?

    var body: some View {
        guard case .title(let text, _) = item.content else { return AnyView(EmptyView()) }
        return AnyView(VStack(spacing: 0) {
            InspectorHeader(session: session, item: item, layer: layer, title: "Title")
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    InspectorSection(title: "Text") {
                        TextEditor(text: $textDraft)
                            .font(.system(size: 13))
                            .frame(height: 54)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color(Theme.controlBackground)))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
                            .onAppear { textDraft = text; editingItem = item.id }
                            .onChange(of: item.id) { textDraft = text; editingItem = item.id }
                            .onChange(of: text) { if textDraft != text { textDraft = text } }
                            .onSubmit { commitText() }
                            // Save the text as one undoable edit when focus leaves the field.
                            .onChange(of: textDraft) { _, _ in scheduleCommit() }
                    }
                    TitleStyleEditor(session: session, item: item)
                    timingSection
                    positionSection
                    comboSection
                }
            }
            Spacer(minLength: 0)
            TitleStyleButtons(session: session, item: item)
            .padding(14)
            .overlay(alignment: .top) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
        })
    }

    // MARK: Sections

    private var timingSection: some View {
        let range = session.resolved.itemTimes[item.id] ?? TimeRange(0, 0)
        let attached: String? = {
            guard case .word(let id, _, _) = item.start, let w = session.project.word(id)?.word else { return nil }
            return "“\(w.text)” · \(Timecode.string(range.start, decimals: 1))"
        }()
        let endWord: String? = {
            guard case .word(let id, _, _) = item.end, let w = session.project.word(id)?.word else { return nil }
            return w.text
        }()
        return InspectorSection(title: "Timing") {
            HStack {
                Text("Attached to").foregroundStyle(Color(Theme.secondaryLabel))
                Spacer()
                Label(attached ?? "a fixed time", systemImage: "link").labelStyle(.titleAndIcon)
                Button("Show") { session.seek(to: range.start) }
                    .buttonStyle(.link)
            }
            .font(.system(size: 12))
            Toggle("Move with speech", isOn: Binding(get: { isAnchored }, set: { setMoveWithSpeech($0) }))
                .toggleStyle(.switch).controlSize(.small)
                .font(.system(size: 12))
            HStack {
                Text("Duration").foregroundStyle(Color(Theme.secondaryLabel))
                Spacer()
                Text(String(format: "%.1f s", range.duration))
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(Theme.controlBackground)))
                if let endWord { Text("to end of “\(endWord)”").foregroundStyle(Color(Theme.secondaryLabel)) }
            }
            .font(.system(size: 12))
            HStack {
                Picker("In", selection: Binding(get: { item.animateIn }, set: { setAnimation(in: $0, out: item.animateOut) })) {
                    animationChoices
                }
                Picker("Out", selection: Binding(get: { item.animateOut }, set: { setAnimation(in: item.animateIn, out: $0) })) {
                    animationChoices
                }
            }
            .font(.system(size: 12))
            // TXT-004: titles name the YouTube chapters (Copy ▸ Copy YouTube Chapters).
            Toggle("Use as chapter", isOn: Binding(get: { item.chapter != false }, set: { on in
                var changed = item
                changed.chapter = on ? nil : false
                session.updateItem(changed, label: on ? "Use title as chapter" : "Not a chapter")
            }))
            .font(.system(size: 12))
            .help("Starts a YouTube chapter named by this title (Copy ▸ Copy YouTube Chapters)")
        }
    }

    private var positionSection: some View {
        InspectorSection(title: "Position") {
            HStack(alignment: .bottom, spacing: 10) {
                PositionPresetGrid(current: item.transform) { setPosition(x: $0, y: $1) }
                PercentField(label: "X", value: item.transform.x) { setPosition(x: $0, y: nil) }
                PercentField(label: "Y", value: item.transform.y) { setPosition(x: nil, y: $0) }
                PercentField(label: "Scale", value: item.transform.scale) { setScale($0) }
            }
            Button("Centre Across") {
                guard case .title(let text, _) = item.content, let look = item.titleLook else { return }
                setPosition(x: session.centredX(text: text, style: look, scale: item.transform.scale), y: nil)
            }
            .controlSize(.small)
            .help("Put the title in the middle, left to right")
            boxWidthRow
        }
    }

    /// The title's box width: as wide as its text, or a set width its words wrap to fit
    /// (also by dragging the box's sides in the preview).
    private var boxWidthRow: some View {
        let saved = item.titleWidth
        let canvas = CGSize(width: session.video.canvas.width, height: session.video.canvas.height)
        // A title as wide as its text starts the slider at the width it is now.
        let natural: Double = {
            guard case .title(let text, _) = item.content, var look = item.titleLook else { return 0.5 }
            look.boxWidth = nil
            return TitleRenderer.shared.width(text, style: look, scale: item.transform.scale, canvas: canvas) ?? 0.5
        }()
        let value = widthDraft ?? saved ?? min(max(natural, TitleStyle.widths.lowerBound), TitleStyle.widths.upperBound)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Box width").font(.system(size: 11))
                Spacer()
                Text(saved == nil && widthDraft == nil ? "Fits the text" : "\(Int((value * 100).rounded()))% of the frame")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
            HStack(spacing: 6) {
                Slider(value: Binding(get: { value }, set: { widthDraft = ($0 * 100).rounded() / 100 }),
                       in: TitleStyle.widths) { editing in
                    if !editing, let w = widthDraft {
                        widthDraft = nil
                        if w != saved { setBoxWidth(w) }
                    }
                }
                .controlSize(.small)
                Button("Fit Text") { setBoxWidth(nil) }
                    .controlSize(.small)
                    .disabled(saved == nil)
                    .help("Make the box as wide as the text again (one line per line you typed)")
            }
        }
        .onChange(of: item.id) { widthDraft = nil }
    }

    private func setBoxWidth(_ width: Double?) {
        var changed = item
        changed.titleWidth = width
        // Keep a wider box inside the frame: move the title left if it would run off the right.
        if let width { changed.transform.x = max(0, min(changed.transform.x, 1 - width)) }
        session.updateItem(changed, label: width == nil ? "Fit title to text" : "Title width")
    }

    private var comboSection: some View {
        InspectorSection(title: "Combo & layer") {
            if let combo = item.comboName {
                HStack {
                    Label("From “\(combo)”", systemImage: "square.3.layers.3d")
                    Spacer()
                    Menu("Edit combo") {
                        Button("Select All Parts") { session.selectComboParts(of: item) }
                        Button("Update Combo from These Parts") { session.updateCombo(from: item) }
                            .disabled(ComboStore.shared.combos.first { $0.name == combo } == nil)
                    }
                    .menuStyle(.button).buttonStyle(.link).fixedSize()
                    .help("Change the parts here (style, sound…), then Update Combo: future inserts use them")
                }
                .font(.system(size: 12))
            }
            HStack(spacing: 8) {
                Button { session.moveSelectedLayer(.forward) } label: {
                    HStack { Text("Forward"); Spacer(); Text("⇧]").foregroundStyle(.secondary) }
                }
                Button { session.moveSelectedLayer(.backward) } label: {
                    HStack { Text("Backward"); Spacer(); Text("⇧[").foregroundStyle(.secondary) }
                }
            }
        }
    }

    // MARK: Edits (each one is an undoable operation)

    private var isAnchored: Bool { if case .word = item.start { true } else { false } }

    @State private var commitTask: Task<Void, Never>?

    /// Typing updates the draft; the edit is saved after a short pause, so a whole word of
    /// typing becomes one undo step rather than one per keystroke.
    private func scheduleCommit() {
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { commitText() }
        }
    }

    private func commitText() {
        guard case .title(let text, let style) = item.content, textDraft != text, editingItem == item.id,
              !textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var changed = item
        changed.content = .title(text: textDraft, style: style)
        session.updateItem(changed, label: "Edit title text")
    }

    @ViewBuilder private var animationChoices: some View {
        Text("None").tag(TextAnimation?.none)
        ForEach(TextAnimation.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
    }

    /// In/out animation, one undoable edit; new titles get the same.
    private func setAnimation(in a: TextAnimation?, out b: TextAnimation?) {
        var changed = item
        changed.animateIn = a
        changed.animateOut = b
        EditorSession.lastTitleAnimation = (a, b)
        session.updateItem(changed, label: "Change title animation")
    }


    private func setPosition(x: Double?, y: Double?) {
        var changed = item
        if let x { changed.transform.x = x }
        if let y { changed.transform.y = y }
        session.updateItem(changed, label: "Move title")
    }

    private func setScale(_ s: Double) {
        var changed = item
        changed.transform.scale = max(0.1, s)
        session.updateItem(changed, label: "Resize title")
    }

    /// Off: pin the item to its current absolute times. On: re-attach to the words there now.
    private func setMoveWithSpeech(_ on: Bool) {
        let range = session.resolved.itemTimes[item.id] ?? TimeRange(0, 0)
        var changed = item
        if on {
            changed.start = session.resolved.anchor(at: range.start)
            changed.end = session.resolved.anchor(at: range.end)
        } else {
            changed.start = .absolute(range.start)
            changed.end = .absolute(range.end)
        }
        session.updateItem(changed, label: on ? "Move with speech" : "Pin to time")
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
