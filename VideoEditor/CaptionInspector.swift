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
                    if style.mode == .wordByWord { spokenWordSection }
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
                    session.libraryVersion += 1          // the library sidebar shows the star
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
                session.libraryVersion += 1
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
                // The user's languages and English, plus this item's own if it's another.
                ForEach(Language.unique(SpokenLanguages.subtitleLanguages() + [captions.translateTo].compactMap { $0 }), id: \.self) {
                    Text($0.name).tag(Language?.some($0))
                }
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
            Text("Translated" + (session.lastTranslationCost.flatMap { $0 > 0 ? $0 : nil }.map { String(format: " · last run $%.3f", $0) } ?? ""))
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
            // Any font installed on this Mac (e.g. Manrope, installed from Google Fonts).
            Picker("Font", selection: Binding(get: { style.font ?? "" }, set: { f in
                change("Caption font") { $0.font = f.isEmpty ? nil : f }
            })) {
                Text("System (SF Pro)").tag("")
                Divider()
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                // A font used on another Mac that isn't installed here.
                if let f = style.font, !Self.families.contains(f) { Text("\(f) (missing)").tag(f) }
            }
            .font(.system(size: 12))
            controls.weightPicker(\.weight)
                .font(.system(size: 12))
            slider("Size", value: \.size, range: 24...130, format: { "\(Int($0)) px" })
            slider("Words per caption", value: \.maxCharactersDouble, range: 10...84,
                   format: { $0 < 30 ? "few" : $0 < 60 ? "some" : "many" })
            // The box the lines wrap in (also dragged by its sides on the preview).
            slider("Box width", value: \.maxWidth, range: CaptionStyle.widths, format: { "\(Int(($0 * 100).rounded()))% of the frame" })
            colorWell("Text", \.color)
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

    /// Word by word: how the word being spoken stands out.
    private var spokenWordSection: some View {
        InspectorSection(title: "Spoken word") {
            colorWell("Colour", \.highlightColor)
            Toggle("Box behind the word", isOn: Binding(get: { style.wordBoxColor != nil }, set: { v in
                change("Spoken word box") { $0.wordBoxColor = v ? "#FFD60A" : nil
                    // A yellow box needs dark letters on it.
                    if v, $0.highlightColor == "#FFD60A" { $0.highlightColor = "#000000" } }
            }))
            .font(.system(size: 12))
            if style.wordBoxColor != nil { colorWell("Box colour", \.wordBoxColorValue) }
            HStack {
                Toggle("Underline", isOn: Binding(get: { style.wordUnderline }, set: { v in change("Spoken word underline") { $0.wordUnderline = v } }))
                Toggle("Bigger", isOn: Binding(get: { style.wordGrow }, set: { v in change("Spoken word bigger") { $0.wordGrow = v } }))
            }
            .font(.system(size: 12))
            Text("Set the colour to the text's colour for no colour change.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
        }
    }

    /// Installed font families, A–Z (read once).
    private static let families: [String] = NSFontManager.shared.availableFontFamilies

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

    private var controls: StyleControls<CaptionStyle> {
        StyleControls(style: style, draft: Binding(get: { draft }, set: { draft = $0 }), kind: "Caption",
                      session: session, colorCommit: \.captionStyleCommit) { setStyle($0, label: $1) }
    }

    private func slider(_ label: String, value: WritableKeyPath<CaptionStyle, Double>,
                        range: ClosedRange<Double>, format: @escaping (Double) -> String) -> some View {
        controls.slider(label, value, range, format: format)
    }

    private func colorWell(_ label: String, _ path: WritableKeyPath<CaptionStyle, String>) -> some View {
        controls.colorWell(label, path)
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
}

extension CaptionStyle {
    /// The spoken-word box colour, for a colour well (only shown while there is a box).
    var wordBoxColorValue: String {
        get { wordBoxColor ?? "#FFD60A" }
        set { wordBoxColor = newValue }
    }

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
                        .help("Ask the AI to translate just this sentence")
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
