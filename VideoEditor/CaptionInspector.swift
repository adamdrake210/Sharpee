import SwiftUI
import AppKit
import EditorCore

/// Inspector for a captions item (CAP-001–005): what it shows (as spoken or translated),
/// its style and position. Every change is one undoable edit; sliders save when released.
struct CaptionInspector: View {
    let session: EditorSession
    let item: Item
    let layer: Layer

    @State private var naming = false
    @State private var newName = ""

    private var captions: Captions {
        if case .captions(let c) = item.content { return c }
        return Captions()
    }
    /// The style being adjusted, if any, else the item's.
    private var draft: CaptionStyle? {
        get { session.captionStyleDraft?.item == item.id ? session.captionStyleDraft?.style : nil }
        nonmutating set { session.captionStyleDraft = newValue.map { (item.id, $0) } }
    }
    private var style: CaptionStyle { draft ?? captions.style }

    var body: some View {
        VStack(spacing: 0) {
            InspectorHeader(session: session, item: item, layer: layer,
                            title: captions.translateTo.map { "\($0.name) subtitles" } ?? "Captions")
                .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separatorSubtle)).frame(height: 1) }
            ScrollView {
                VStack(spacing: 0) {
                    textSection
                    if captions.translateTo != nil {
                        SubtitleTextEditor(session: session, item: item, captions: captions)
                    }
                    styleSection
                    lookSection
                    positionSection
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Save Style…") { newName = style.name; naming = true }.frame(maxWidth: .infinity)
                Button(isDefault ? "Default Style" : "Make Default") {
                    CaptionLibrary.setDefault(style.name, translated: captions.translateTo != nil, short: isShort)
                    if CaptionLibrary.style(named: style.name) != style { CaptionLibrary.save(style) }
                    draft = nil
                }
                .disabled(isDefault)
                .help((captions.translateTo == nil ? "New captions" : "New translated subtitles") + (isShort ? " in Shorts get this style." : " get this style."))
                .frame(maxWidth: .infinity)
            }
            .padding(14)
        }
        .alert("Save caption style", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                var s = style
                s.name = newName.trimmingCharacters(in: .whitespaces)
                guard !s.name.isEmpty else { return }
                CaptionLibrary.save(s)
                setStyle(s, label: "Caption style")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved styles can be used in every project. A built-in name replaces that built-in style.")
        }
        .onChange(of: item.id) { draft = nil }
    }

    private var isDefault: Bool {
        CaptionLibrary.isDefault(style.name, translated: captions.translateTo != nil, short: isShort)
            && CaptionLibrary.defaultStyle(translated: captions.translateTo != nil, short: isShort) == style
    }

    /// In a Short, "Make Default" sets the Shorts default (they have their own).
    private var isShort: Bool { session.video.kind == .short
    }

    // MARK: Sections

    private var textSection: some View {
        InspectorSection(title: "Text") {
            Picker("", selection: Binding(get: { captions.translateTo }, set: { lang in
                session.updateCaptions(item.id, label: lang == nil ? "Show as spoken" : "Translate subtitles") { c, _ in
                    c.translateTo = lang
                }
                if lang != nil { session.translate(item.id) }
            })) {
                Text("As spoken").tag(Language?.none)
                Text("English").tag(Language?.some(.en))
                Text("Czech").tag(Language?.some(.cs))
            }
            .pickerStyle(.segmented).labelsHidden()

            if captions.translateTo != nil { translationStatus }

            Toggle("Show on the video", isOn: Binding(get: { captions.onVideo }, set: { on in
                session.updateCaptions(item.id, label: on ? "Show captions on video" : "Captions in file only") { c, _ in c.onVideo = on }
            }))
            .font(.system(size: 12))
            Text(captions.onVideo ? "Also written to the subtitle file on export."
                                  : "Only in the subtitle file (.srt) on export, for viewers to switch on.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
        }
    }

    @ViewBuilder
    private var translationStatus: some View {
        let missing = session.untranslatedCount(item)
        if let progress = session.translating[item.id] {
            HStack {
                ProgressView(value: progress).controlSize(.small)
                Button("Stop") { session.cancelTranslation(item.id) }.controlSize(.small)
            }
        } else if missing > 0 {
            HStack {
                Text("\(missing) sentence\(missing == 1 ? "" : "s") to translate")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                Spacer()
                Button("Translate") { session.translate(item.id) }.controlSize(.small)
            }
        } else {
            Text("Translated" + (session.lastTranslationCost.map { String(format: " · last run $%.3f", $0) } ?? ""))
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
        }
    }

    private var styleSection: some View {
        InspectorSection(title: "Style") {
            Picker("", selection: Binding(get: { style.name }, set: { name in
                if let s = CaptionLibrary.style(named: name) { setStyle(s, label: "Caption style") }
            })) {
                ForEach(CaptionLibrary.all, id: \.name) { Text($0.name).tag($0.name) }
                if CaptionLibrary.style(named: style.name) == nil { Text(style.name).tag(style.name) }
            }
            .labelsHidden()
            Picker("", selection: Binding(get: { style.mode }, set: { m in change("Caption animation") { $0.mode = m } })) {
                Text("Static").tag(CaptionStyle.Mode.static)
                Text("Word by word").tag(CaptionStyle.Mode.wordByWord)
            }
            .pickerStyle(.segmented).labelsHidden()
        }
    }

    private var lookSection: some View {
        InspectorSection(title: "Look") {
            slider("Size", value: \.size, range: 24...130, format: { "\(Int($0)) px" })
            slider("Words per caption", value: \.maxCharactersDouble, range: 10...84,
                   format: { $0 < 30 ? "few" : $0 < 60 ? "some" : "many" })
            // The box the lines wrap in (also dragged by its sides on the preview).
            slider("Box width", value: \.maxWidth, range: CaptionStyle.widths, format: { "\(Int(($0 * 100).rounded()))% of the frame" })
            Picker("Weight", selection: Binding(get: { Self.weights.min { abs($0.1 - style.weight) < abs($1.1 - style.weight) }!.1 },
                                                set: { w in change("Caption weight") { $0.weight = w } })) {
                ForEach(Self.weights, id: \.1) { Text($0.0).tag($0.1) }
            }
            .font(.system(size: 12))
            HStack {
                colorWell("Text", \.color)
                if style.mode == .wordByWord { colorWell("Spoken word", \.highlightColor) }
            }
            slider("Outline", value: \.outlineWidth, range: 0...14, format: { $0 == 0 ? "none" : "\(Int($0)) px" })
            HStack {
                Toggle("Shadow", isOn: Binding(get: { style.shadow }, set: { v in change("Caption shadow") { $0.shadow = v } }))
                Toggle("Capitals", isOn: Binding(get: { style.uppercase }, set: { v in change("Caption capitals") { $0.uppercase = v } }))
            }
            .font(.system(size: 12))
            Toggle("Box behind text", isOn: Binding(get: { style.boxColor != nil }, set: { v in
                change("Caption box") { $0.boxColor = v ? "#000000" : nil }
            }))
            .font(.system(size: 12))
            if style.boxColor != nil {
                slider("Box opacity", value: \.boxOpacity, range: 0.1...1, format: { "\(Int($0 * 100))%" })
            }
        }
    }

    private var positionSection: some View {
        InspectorSection(title: "Position") {
            HStack(spacing: 6) {
                // Bottom: just above the subtitles for captions, at the very bottom for subtitles.
                ForEach([("Top", 0.2), ("Middle", 0.6), ("Bottom", captions.defaultTransform.y)], id: \.0) { name, y in
                    Button(name) {
                        session.updateCaptions(item.id, label: "Move captions") { _, item in
                            item.transform.x = 0.5; item.transform.y = y
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Text("Or drag the captions on the video.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
        }
    }

    // MARK: Controls

    private static let weights: [(String, Double)] = [("Regular", 0), ("Medium", 0.23), ("Semibold", 0.3),
                                                      ("Bold", 0.4), ("Heavy", 0.56), ("Black", 0.62)]

    /// A labelled slider. While dragging it changes `draft` only; on release it saves.
    private func slider(_ label: String, value: WritableKeyPath<CaptionStyle, Double>,
                        range: ClosedRange<Double>, format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(format(style[keyPath: value])).foregroundStyle(Color(Theme.secondaryLabel))
            }
            .font(.system(size: 11))
            Slider(value: Binding(get: { style[keyPath: value] }, set: { v in
                var s = style; s[keyPath: value] = v; draft = s
            }), in: range) { editing in
                if !editing, let d = draft { setStyle(d, label: "Caption \(label.lowercased())"); draft = nil }
            }
            .controlSize(.small)
        }
    }

    private func colorWell(_ label: String, _ path: WritableKeyPath<CaptionStyle, String>) -> some View {
        ColorPicker(label, selection: Binding(get: { Color(cgColor: CaptionRenderer.color(style[keyPath: path])) },
                                              set: { c in
            // The colour panel sends a stream of changes: show them at once, save when it settles.
            let hex = Self.hex(c)
            guard hex != style[keyPath: path] else { return }
            var s = style; s[keyPath: path] = hex; draft = s
            session.captionStyleCommit?.cancel()
            session.captionStyleCommit = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let d = draft else { return }
                setStyle(d, label: "Caption colour"); draft = nil
            }
        }), supportsOpacity: false)
        .font(.system(size: 12))
    }

    private func change(_ label: String, _ body: (inout CaptionStyle) -> Void) {
        var s = style
        body(&s)
        setStyle(s, label: label)
    }

    /// Saves a new style on the item. A changed style keeps its name until saved under a new one.
    private func setStyle(_ s: CaptionStyle, label: String) {
        session.updateCaptions(item.id, label: label) { c, _ in c.style = s }
    }

    static func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

extension CaptionStyle {
    /// `maxCharacters` as a Double, for a slider.
    var maxCharactersDouble: Double {
        get { Double(maxCharacters) }
        set { maxCharacters = Int(newValue.rounded()) }
    }
}


/// "Subtitle at the playhead": the sentence being spoken there and its translation, which
/// can be typed over (e.g. a sentence that came back untranslated, or wasn't translated
/// because the transcriber took Czech for English). ◀ ▶ step through the sentences.
struct SubtitleTextEditor: View {
    let session: EditorSession
    let item: Item
    let captions: Captions
    @State private var text = ""
    @State private var editingFor = ""        // the spoken sentence `text` belongs to
    @FocusState private var focused: Bool

    var body: some View {
        let found = CaptionCues.sentence(at: session.playhead, item: item, captions: captions,
                                         resolved: session.resolved, project: session.project)
        InspectorSection(title: "Subtitle at the playhead") {
            if let found {
                let spoken = found.sentence.text
                HStack(alignment: .top) {
                    Text(spoken)
                        .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless).help("Previous sentence")
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless).help("Next sentence")
                }
                TextField("Type the \(captions.translateTo?.name ?? "translation")…", text: $text, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($focused)
                    .onSubmit { save(spoken) }
                HStack {
                    if found.translation == nil {
                        Text(found.sentence.language == captions.translateTo
                             ? "Shown as spoken: it was heard as \(found.sentence.language.name)."
                             : "Not translated yet.")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Translate Again") { session.translateAgain(item.id, sentence: found.sentence) }
                        .controlSize(.small)
                        .disabled(session.translating[item.id] != nil)
                        .help("Ask Claude to translate just this sentence")
                    Button("Save") { save(spoken) }
                        .controlSize(.small)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines) == (found.translation ?? ""))
                }
                Text("Your text replaces the translation of this sentence, on the video and in the subtitle file. Clear it and Save to translate automatically again.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { load(found.sentence.text, found.translation) }
                    .onChange(of: found.sentence.text) { load(found.sentence.text, found.translation) }
                    .onChange(of: found.translation) { if !focused { load(found.sentence.text, found.translation) } }
            } else {
                Text("Move the playhead into these subtitles to edit one.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            }
        }
    }

    private func load(_ spoken: String, _ translation: String?) {
        editingFor = spoken
        text = translation ?? ""
    }

    private func save(_ spoken: String) {
        guard spoken == editingFor else { return }
        session.setTranslation(item.id, spoken: spoken, to: text)
    }

    /// Moves the playhead to the start of the previous or next sentence.
    private func step(_ direction: Int) {
        let starts = CaptionCues.sentenceStarts(item: item, resolved: session.resolved, project: session.project)
        let t = session.playhead
        let target = direction > 0 ? starts.first { $0 > t + 0.01 } : starts.last { $0 < t - 0.3 }
        if let target { session.seek(to: target + 0.01) }
    }
}
