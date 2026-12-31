import SwiftUI
import EditorCore

/// Settings ▸ AI ▸ Animation styles (ANIM-002): the looks the AI's animations follow (colours,
/// font, background, motion, anything else in words). One is the default. They're Markdown
/// files, so they can also be edited in any text editor (Show in Finder).
struct AnimationStylesSettings: View {
    private let store = AnimationStyleStore.shared
    @AppStorage(AnimationStyleStore.defaultKey, store: .app) private var defaultName = ""
    @State private var editing: AnimationStyleDraft?
    @State private var deleting: AnimationStyle?

    var body: some View {
        Section {
            ForEach(store.styles) { style in
                HStack(spacing: 10) {
                    Swatches(colours: style.colours)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(style.name).font(.system(size: 13, weight: .medium))
                            if style.name == store.defaultStyle.name {
                                Text("Default").font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color(Theme.accent).opacity(0.2), in: Capsule())
                            }
                        }
                        Text("\(style.font) · \(style.motion.name)\(style.notes.isEmpty ? "" : " · " + style.notes)")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if style.name != store.defaultStyle.name {
                        Button("Make Default") { store.setDefault(style); defaultName = style.name }
                    }
                    Button("Edit") { editing = AnimationStyleDraft(style) }
                    Button { deleting = style } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Move this style to the Trash")
                }
            }
            HStack {
                Button { editing = AnimationStyleDraft(nil) } label: { Label("New Style", systemImage: "plus") }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.open(AnimationStyleStore.folder) }
                Button("Reload") { store.reload() }
                    .help("Read the files again after editing them elsewhere")
            }
        } header: {
            Text("Animation styles")
        } footer: {
            Text("The look of the animations the AI makes (\"Animate\" on selected words, or ask in ⌘K): your colours, font and how things move. The default is used unless you name another.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { draft in AnimationStyleEditor(draft: draft) }
        .confirmationDialog("Move \"\(deleting?.name ?? "")\" to the Trash?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = deleting { store.delete(s) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        }
    }
}

/// A style's colours as small dots.
private struct Swatches: View {
    let colours: [String]
    var body: some View {
        HStack(spacing: -4) {
            ForEach(Array(colours.prefix(4).enumerated()), id: \.offset) { _, hex in
                Circle().fill(Color(nsColor: NSColor(hex: hex)))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color(Theme.separator)))
            }
        }
        .frame(width: 52, alignment: .leading)
    }
}

/// A style being edited (nil original: a new one).
struct AnimationStyleDraft: Identifiable {
    let id = UUID()
    let original: AnimationStyle?
    init(_ original: AnimationStyle?) { self.original = original }
}

/// The editor for one style: a short form, which writes the style's file.
struct AnimationStyleEditor: View {
    let draft: AnimationStyleDraft
    @State private var name = ""
    @State private var colours: [Color] = []
    @State private var font = ""
    @State private var solidBackground = true
    @State private var background = Color.black
    @State private var motion = AnimationStyle.Motion.snappy
    @State private var notes = ""
    @State private var error: String?
    @State private var reading = false
    @State private var readNote: String?
    @State private var dropTargeted = false
    @Environment(\.dismiss) private var dismiss

    /// Font families installed on this Mac, for the font menu (not the system's hidden ones).
    private static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original == nil ? "New Animation Style" : "Edit Animation Style").font(.system(size: 15, weight: .semibold))
            pictureRow
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Bold green"))
                LabeledContent("Colours") {
                    HStack {
                        ForEach(colours.indices, id: \.self) { i in
                            ColorPicker("", selection: $colours[i], supportsOpacity: false).labelsHidden()
                        }
                        if colours.count < 4 {
                            Button { colours.append(.white) } label: { Image(systemName: "plus") }
                                .help("Add a colour")
                        }
                        if colours.count > 1 {
                            Button { colours.removeLast() } label: { Image(systemName: "minus") }
                                .help("Remove the last colour")
                        }
                    }
                }
                Picker("Font", selection: $font) {
                    ForEach(Self.families.contains(font) ? Self.families : [font] + Self.families, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                LabeledContent("Full-screen background") {
                    HStack {
                        Toggle("Solid", isOn: $solidBackground)
                        if solidBackground { ColorPicker("", selection: $background, supportsOpacity: false).labelsHidden() }
                    }
                }
                Picker("Motion", selection: $motion) {
                    ForEach(AnimationStyle.Motion.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Anything else") {
                    TextEditor(text: $notes)
                        .font(.system(size: 12))
                        .frame(height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Text("e.g. \"thick hand-drawn lines, no emoji, labels in capitals\"").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 560)
        // A picture dropped anywhere on the editor fills it in too.
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage else { return }
                    Task { @MainActor in read(image) }
                }
                return true
            }
            return false
        }
        .overlay {
            if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(Color(Theme.accent), lineWidth: 3) }
        }
        .onAppear {
            let style = draft.original ?? AnimationStyle(name: "", colours: AnimationStyle.clean.colours, font: AnimationStyle.clean.font,
                                                         background: AnimationStyle.clean.background, motion: .snappy)
            name = style.name
            colours = style.colours.map { Color(nsColor: NSColor(hex: $0)) }
            font = style.font
            solidBackground = style.background != nil
            background = Color(nsColor: NSColor(hex: style.background ?? "#111111"))
            motion = style.motion
            notes = style.notes
        }
    }

    /// "From a Picture…" / "Paste Picture": the AI suggests the style from a screenshot.
    private var pictureRow: some View {
        HStack(spacing: 8) {
            Button("From a Picture…") { choosePicture() }
                .disabled(reading)
            Button("Paste Picture") { if let image = NSImage(pasteboard: .general) { read(image) } }
                .disabled(reading || !NSImage.canInit(with: .general))
            if reading {
                ProgressView().controlSize(.small)
                Text("Looking at the picture…").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text(readNote ?? "A screenshot of your app, website or thumbnail: the AI picks the colours, font and feel.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a screenshot of your app, website or a thumbnail"
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        read(image)
    }

    /// Sends the picture to the AI and fills in the form with its suggestion (the name only
    /// if there isn't one yet).
    private func read(_ image: NSImage) {
        guard let key = AssistantClient.testURL != nil ? "test" : APIKeyStore.key else {
            error = "Add your \(AIProvider.chosen.name) API key in Settings ▸ API Keys to make a style from a picture."
            return
        }
        reading = true
        error = nil
        Task {
            defer { reading = false }
            do {
                let (style, cost) = try await StylePictureReader(apiKey: key).read(image, fonts: Self.families)
                if name.trimmingCharacters(in: .whitespaces).isEmpty { name = style.name }
                colours = style.colours.map { Color(nsColor: NSColor(hex: $0)) }
                font = style.font
                solidBackground = style.background != nil
                if let bg = style.background { background = Color(nsColor: NSColor(hex: bg)) }
                motion = style.motion
                notes = style.notes
                readNote = "Filled in from the picture" + (cost > 0 ? String(format: " ($%.2f)", cost) : "") + ". Check it, then Save."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        let style = AnimationStyle(name: name.trimmingCharacters(in: .whitespaces),
                                   colours: colours.map(StyleEditing.hex),
                                   font: font,
                                   background: solidBackground ? StyleEditing.hex(background) : nil,
                                   motion: motion,
                                   notes: notes.trimmingCharacters(in: .whitespacesAndNewlines))
        if style.name != draft.original?.name,
           AnimationStyleStore.shared.styles.contains(where: { $0.name.lowercased() == style.name.lowercased() }) {
            error = "There's already a style called \"\(style.name)\"."
            return
        }
        do {
            try AnimationStyleStore.shared.save(style, replacing: draft.original?.name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
