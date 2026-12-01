import SwiftUI
import AppKit
import EditorCore

/// The "Style" and "Look" sections of the title inspector (QUICK-005): pick a saved style, or
/// change the font, size, colours and background. Every change is one undoable edit (sliders
/// and colours save when they settle). Changing a title's look doesn't change the saved style
/// until Save Style; Make Default makes new titles use it.
struct TitleStyleEditor: View {
    let session: EditorSession
    let item: Item

    /// The look shown: being adjusted, or the title's own.
    private var style: TitleStyle { session.titleLook(item) ?? .yellowTile }
    private var draft: TitleStyle? {
        get { session.titleStyleDraft?.item == item.id ? session.titleStyleDraft?.style : nil }
        nonmutating set { session.titleStyleDraft = newValue.map { (item.id, $0) } }
    }

    var body: some View {
        let _ = session.libraryVersion          // redraw when saved styles change
        styleSection
        lookSection
    }

    // MARK: Sections

    private var styleSection: some View {
        InspectorSection(title: "Style") {
            Picker("", selection: Binding(get: { style.name }, set: { name in
                if let s = TitleLibrary.style(named: name) { setLook(s, label: "Title style") }
            })) {
                ForEach(TitleLibrary.all, id: \.name) { s in
                    Text(TitleLibrary.isDefault(s.name) ? "\(s.name) (default)" : s.name).tag(s.name)
                }
                if TitleLibrary.style(named: style.name) == nil { Text(style.name).tag(style.name) }
            }
            .labelsHidden()
            if let saved = TitleLibrary.style(named: style.name), saved != style {
                HStack {
                    Text("Changed from the saved style").font(.system(size: 11)).foregroundStyle(.orange)
                    Spacer()
                    Button("Revert") { setLook(saved, label: "Revert title style") }.controlSize(.small)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 6)], spacing: 6) {
                ForEach(TitleLibrary.all, id: \.name) { s in
                    TitleStyleThumbnail(style: s, selected: s.name == style.name, isDefault: TitleLibrary.isDefault(s.name))
                        .onTapGesture { setLook(s, label: "Title style") }
                }
            }
        }
    }

    private var lookSection: some View {
        InspectorSection(title: "Look") {
            Picker("Font", selection: Binding(get: { style.font ?? "" }, set: { f in
                change("Title font") { $0.font = f.isEmpty ? nil : f }
            })) {
                Text("System (SF Pro)").tag("")
                Divider()
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                // A font used on another Mac that isn't installed here.
                if let f = style.font, !Self.families.contains(f) { Text("\(f) (missing)").tag(f) }
            }
            .font(.system(size: 12))
            HStack {
                Picker("Weight", selection: Binding(get: { Self.weights.min { abs($0.1 - style.weight) < abs($1.1 - style.weight) }!.1 },
                                                    set: { w in change("Title weight") { $0.weight = w } })) {
                    ForEach(Self.weights, id: \.1) { Text($0.0).tag($0.1) }
                }
                Picker("", selection: Binding(get: { style.align }, set: { a in change("Title alignment") { $0.align = a } })) {
                    Image(systemName: "text.alignleft").tag(TitleStyle.Align.left)
                    Image(systemName: "text.aligncenter").tag(TitleStyle.Align.center)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("How the lines of a title with several lines line up")
            }
            .font(.system(size: 12))
            slider("Size", \.size, TitleStyle.sizes) { "\(Int($0)) px" }
            HStack {
                colorWell("Text", \.color)
                Toggle("Capitals", isOn: Binding(get: { style.uppercase }, set: { v in change("Title capitals") { $0.uppercase = v } }))
            }
            .font(.system(size: 12))

            Toggle("Box behind text", isOn: Binding(get: { style.boxColor != nil }, set: { v in
                change("Title box") { $0.boxColor = v ? "#000000" : nil }
            }))
            .font(.system(size: 12))
            if style.boxColor != nil {
                HStack {
                    colorWell("Box", \.boxColorOrBlack)
                    Spacer()
                }
                slider("Box opacity", \.boxOpacity, 0.1...1) { "\(Int($0 * 100))%" }
            }

            Toggle("First letter in a tile", isOn: Binding(get: { style.tileColor != nil }, set: { v in
                change("Title tile") { $0.tileColor = v ? "#FFD60A" : nil }
            }))
            .font(.system(size: 12))
            .help("“Ř — the hardest sound” puts “Ř” in the tile; without a dash, the first letter")
            if style.tileColor != nil {
                HStack {
                    colorWell("Tile", \.tileColorOrYellow)
                    colorWell("Letter", \.tileTextColor)
                }
            }

            slider("Outline", \.outlineWidth, 0...14) { $0 < 0.5 ? "none" : "\(Int($0)) px" }
            if style.outlineWidth >= 0.5 { colorWell("Outline colour", \.outlineColor) }
            HStack {
                Toggle("Shadow", isOn: Binding(get: { style.shadow }, set: { v in change("Title shadow") { $0.shadow = v } }))
                Toggle("Line under", isOn: Binding(get: { style.underline }, set: { v in change("Title line") { $0.underline = v } }))
            }
            .font(.system(size: 12))
        }
    }

    // MARK: Controls

    /// Installed font families, A–Z (read once).
    private static let families: [String] = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }.sorted()

    private static let weights: [(String, Double)] = [("Regular", 0), ("Medium", 0.23), ("Semibold", 0.3),
                                                      ("Bold", 0.4), ("Heavy", 0.56), ("Black", 0.62)]

    /// A labelled slider: while dragging it changes the draft only; on release it saves.
    private func slider(_ label: String, _ value: WritableKeyPath<TitleStyle, Double>,
                        _ range: ClosedRange<Double>, format: @escaping (Double) -> String) -> some View {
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
                if !editing, let d = draft { setLook(d, label: "Title \(label.lowercased())") }
            }
            .controlSize(.small)
        }
    }

    private func colorWell(_ label: String, _ path: WritableKeyPath<TitleStyle, String>) -> some View {
        ColorPicker(label, selection: Binding(get: { Color(cgColor: CaptionRenderer.color(style[keyPath: path])) },
                                              set: { c in
            // The colour panel sends a stream of changes: show them at once, save when it settles.
            let hex = CaptionInspector.hex(c)
            guard hex != style[keyPath: path] else { return }
            var s = style; s[keyPath: path] = hex; draft = s
            session.titleStyleCommit?.cancel()
            session.titleStyleCommit = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let d = draft else { return }
                setLook(d, label: "Title colour")
            }
        }), supportsOpacity: false)
        .font(.system(size: 12))
    }

    private func change(_ label: String, _ body: (inout TitleStyle) -> Void) {
        var s = style
        body(&s)
        setLook(s, label: label)
    }

    /// Saves a new look on the title. A changed look keeps its style's name until saved under
    /// a new one.
    private func setLook(_ s: TitleStyle, label: String) {
        draft = nil
        guard s != item.titleLook else { return }
        var changed = item
        changed.setTitleLook(s)
        session.updateItem(changed, label: label)
    }
}

/// The buttons under the title inspector: Update Style (when the look was changed), Save as New
/// Style…, Make Default, Use on All Titles.
///
/// Editing a style: change a title's look, then Update Style saves it under the style's own
/// name, so new titles in that style (and new titles, if it's the default) get it. A built-in
/// style can be changed too; right-click it in the library ▸ Restore Built-in Style undoes that.
/// Titles already made keep their own look (Use on All Titles brings them up to date).
struct TitleStyleButtons: View {
    let session: EditorSession
    let item: Item
    @State private var naming = false
    @State private var newName = ""

    private var style: TitleStyle { session.titleLook(item) ?? .yellowTile }
    /// The look is the default style, exactly as saved.
    private var isDefault: Bool { TitleLibrary.isDefault(style.name) && TitleLibrary.defaultStyle == style }
    /// The look was changed from the style it's named after.
    private var isChanged: Bool { TitleLibrary.style(named: style.name).map { $0 != style } ?? false }

    var body: some View {
        let _ = session.libraryVersion
        return VStack(spacing: 8) {
            if isChanged {
                Button("Update “\(style.name)”") {
                    TitleLibrary.save(style)
                    session.libraryVersion += 1
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.borderedProminent)
                .help("Save these changes into the style itself: new titles in it get them (titles already made keep their look)")
            }
            HStack(spacing: 8) {
                Button("Save as New…") {
                    newName = TitleLibrary.nextName
                    naming = true
                }
                .frame(maxWidth: .infinity)
                .help("Save this look under a new name, to use on other titles in any project")
                Button(isDefault ? "Default Style" : "Make Default") {
                    // A changed look is saved into its style first, so the default is what's shown.
                    if isChanged || TitleLibrary.style(named: style.name) == nil { TitleLibrary.save(style) }
                    TitleLibrary.setDefault(style.name)
                    session.libraryVersion += 1
                }
                .disabled(isDefault)
                .help("New titles get this style")
                .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Button("Use on All Titles") { session.useTitleStyleOnAllTitles(style) }
                    .frame(maxWidth: .infinity)
                    .help("Give every title in this video this look")
                Button("Save as Combo…") { session.askToSaveCombo() }.frame(maxWidth: .infinity)
                    .help("Save this title (⇧-click to add the sound under it first) as a combo (⌘⇧S)")
            }
        }
        .controlSize(.regular)
        .alert("Save title style", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                var s = style
                s.name = newName.trimmingCharacters(in: .whitespaces)
                guard !s.name.isEmpty else { return }
                TitleLibrary.save(s)
                var changed = item
                changed.setTitleLook(s)
                session.updateItem(changed, label: "Save title style")
                session.libraryVersion += 1
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved styles can be used on titles in every project.")
        }
    }
}

/// A small picture of a title style: its first letters in its font and colours.
struct TitleStyleThumbnail: View {
    let style: TitleStyle
    let selected: Bool
    /// Show a star (passed in, not looked up here, so the picture redraws when the default changes).
    var isDefault = false

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(white: 0.35))
            .overlay {
                if let r = TitleRenderer.shared.render("Aa", style: style, scale: 1, canvas: CGSize(width: 330, height: 330)) {
                    Image(decorative: r.image, scale: 2).resizable().scaledToFit().padding(5)
                }
            }
            .frame(height: 38)
            .overlay(alignment: .topTrailing) {
                if isDefault {
                    Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.yellow).padding(3)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color(Theme.accentSelectionRing) : .clear, lineWidth: 2))
            .help(style.name + (isDefault ? " (default)" : ""))
    }
}

private extension TitleStyle {
    /// Colour wells for optional colours (only shown when they're on).
    var boxColorOrBlack: String {
        get { boxColor ?? "#000000" }
        set { boxColor = newValue }
    }
    var tileColorOrYellow: String {
        get { tileColor ?? "#FFD60A" }
        set { tileColor = newValue }
    }
}
