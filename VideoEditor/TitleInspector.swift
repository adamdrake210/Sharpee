import SwiftUI
import EditorCore

/// The inspector for a selected title: its text, style, timing, position and combo.
struct TitleInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer
    @State private var textDraft = ""
    @State private var editingItem: ItemID?
    /// The box width slider's value while dragging (saved on release).
    @State private var widthDraft: Double?

    var body: some View {
        if case .title(let text, _) = item.content {
            VStack(spacing: 0) {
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
            }
        }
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
            Toggle("Move with speech", isOn: Binding(get: { isAnchored }, set: { session.setMoveWithSpeech(item, $0) }))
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
            animationTemplateRow
            // TXT-004: titles name the YouTube chapters (Copy ▸ Copy YouTube Chapters).
            Toggle("Use as chapter", isOn: Binding(get: { item.chapter != false }, set: { on in
                change(on ? "Use title as chapter" : "Not a chapter") { $0.chapter = on ? nil : false }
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
        change(width == nil ? "Fit title to text" : "Title width") { changed in
            changed.titleWidth = width
            // Keep a wider box inside the frame: move the title left if it would run off the right.
            if let width { changed.transform.x = max(0, min(changed.transform.x, 1 - width)) }
        }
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

    private var isAnchored: Bool { !item.start.isAbsolute }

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
        change("Edit title text") { $0.content = .title(text: textDraft, style: style) }
    }

    @ViewBuilder private var animationChoices: some View {
        Text("None").tag(TextAnimation?.none)
        ForEach(TextAnimation.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
    }

    /// In/out animation, one undoable edit; new titles get the same.
    private func setAnimation(in a: TextAnimation?, out b: TextAnimation?) {
        EditorSession.lastTitleAnimation = (a, b)
        change("Change title animation") { $0.animateIn = a; $0.animateOut = b }
    }


    private func setPosition(x: Double?, y: Double?) {
        change("Move title") { changed in
            if let x { changed.transform.x = x }
            if let y { changed.transform.y = y }
        }
    }

    private func setScale(_ s: Double) {
        change("Resize title") { $0.transform.scale = max(0.1, s) }
    }

    /// One undoable change to the title.
    private func change(_ label: String, _ body: (inout Item) -> Void) {
        var changed = item
        body(&changed)
        session.updateItem(changed, label: label)
    }
}

extension TitleInspector {
    /// Which library animation this title's In/Out is (LIB-009), or a button to save it as one.
    @ViewBuilder var animationTemplateRow: some View {
        let _ = session.libraryVersion
        HStack {
            if let template = TextAnimationLibrary.template(in: item.animateIn, out: item.animateOut) {
                Label("\(template.name) (in the library)", systemImage: "wand.and.sparkles")
                    .foregroundStyle(Color(Theme.secondaryLabel))
            } else {
                Text(TextAnimationTemplate.describe(in: item.animateIn, out: item.animateOut))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                Spacer()
                Button("Save to Library") { session.saveAnimation(of: item) }
                    .controlSize(.small)
                    .help("Keep this In and Out as a text animation in the library, for every project")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
    }
}
