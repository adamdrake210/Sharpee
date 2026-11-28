import SwiftUI
import EditorCore

/// Settings ▸ General ▸ End card: the branded screen added at the end of every new Short
/// (and with project menu ▸ Add End Card). A preview shows it as it will look.
struct EndCardSettings: View {
    @State private var card = EndCardStore.card

    var body: some View {
        Section {
            Toggle("Add an end card to new Shorts", isOn: $card.enabled)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Title", text: $card.title)
                    TextField("Second line", text: $card.subtitle)
                    HStack {
                        TextField("Font", text: $card.font).frame(width: 160)
                        Text(EndCardRenderer.isInstalled(card.font) ? "Installed" : "Not installed: using the system font")
                            .font(.system(size: 11))
                            .foregroundStyle(EndCardRenderer.isInstalled(card.font) ? Color.secondary : Color.orange)
                    }
                    ColorPicker("Background", selection: Binding(get: { Color(cgColor: EndCardRenderer.color(card.background)) },
                                                                set: { card.background = Self.hex($0) }),
                                supportsOpacity: false)
                    HStack {
                        Text("Title size")
                        Slider(value: $card.titleSize, in: 60...220)
                    }
                    HStack {
                        Text("Second line size")
                        Slider(value: $card.subtitleSize, in: 24...120)
                    }
                    Stepper("Length: \(Int(card.seconds)) s", value: $card.seconds, in: 2...10)
                }
                // Preview (the card for a Short, small).
                if let image = EndCardRenderer.draw(card, width: 270, height: 480) {
                    Image(decorative: image, scale: 1)
                        .resizable().frame(width: 108, height: 192)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.controlBorder)))
                }
            }
        } header: {
            Text("End card")
        } footer: {
            Text("A coloured screen with your channel name and website at the end of each new Short. Project menu ▸ Add End Card puts it on any video. Fonts must be installed on this Mac (e.g. Manrope from fonts.google.com: download, double-click, Install).")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .onChange(of: card) { EndCardStore.card = card }
    }

    /// A colour as "#RRGGBB".
    static func hex(_ color: Color) -> String {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return "#FFFFFF" }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
