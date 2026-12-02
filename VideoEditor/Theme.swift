import AppKit
import SwiftUI
import EditorCore

/// Colours and sizes from the design handoff (`docs/handoff/tokens.json`).
///
/// Each colour has a light and a dark value. `NSColor(name:dynamicProvider:)` makes a colour
/// that picks the right one whenever it's drawn, so the whole app follows the system
/// appearance with no extra code. Where macOS has a matching system colour (label, separator…)
/// we use that instead (handoff §4).
enum Theme {
    // MARK: Backgrounds
    static let windowBackground = dynamic("#F3F3F5", "#2B2B2E")
    static let sidebarBackground = dynamic("#EEEEF1", "#242427")
    static let contentBackground = NSColor.textBackgroundColor
    static let viewerBackground = dynamic("#E1E1E5", "#111113")
    static let fieldFill = dynamic(light: NSColor(white: 0, alpha: 0.055), dark: NSColor(white: 1, alpha: 0.08))
    static let controlBackground = dynamic("#FFFFFF", "#3A3A3E")
    static let controlBorder = dynamic("#CFCFD5", "#4B4B50")

    // MARK: Lines and text
    static let separator = NSColor.separatorColor
    static let separatorSubtle = dynamic("#E8E8EC", "#2F2F33")
    static let label = NSColor.labelColor
    static let secondaryLabel = dynamic("#626268", "#A4A4AB")

    // MARK: Accent
    /// The light value is a little darker than the system blue so accent text passes 4.5:1.
    static let accent = dynamic("#0A66D9", "#4C9DFF")
    static let accentSelectionRing = dynamic("#0A84FF", "#4C9DFF")
    static let accentFill = dynamic(light: hex("#0A66D9", alpha: 0.13), dark: hex("#4C9DFF", alpha: 0.24))
    static let onAccent = dynamic("#FFFFFF", "#0B1A2E")

    // MARK: Editing marks
    static let statusOK = dynamic("#2E9E46", "#5BD06A")
    static let snapGuide = dynamic("#E0287A", "#FF4F9A")
    static let cutMarker = dynamic("#E0560B", "#FF8A4A")
    /// Markers with instructions (FLOW-002): flags on the ruler.
    static let marker = dynamic("#B5179E", "#F062D8")
    static let zoomMarker = dynamic("#C99A06", "#FFD60A")
    static let zoomMarkerFill = dynamic(light: hex("#FFD60A", alpha: 0.55), dark: hex("#FFD60A", alpha: 0.30))
    static let gapHatch = dynamic(light: NSColor(white: 0, alpha: 0.16), dark: NSColor(white: 1, alpha: 0.16))
    static let clipBackground = dynamic("#E4E4E8", "#333337")
    static let clipBorder = dynamic("#C9C9CF", "#46464B")
    static let spineTrack = dynamic("#F7F7F9", "#202023")
    static let waveform = dynamic("#6A7FA0", "#8FA6CC")
    static let recordRed = NSColor(hex: "#FF3B30")

    // MARK: Layer colours
    struct LayerColors {
        let stroke: NSColor
        let fill: NSColor
        let onSolid: NSColor
    }

    static func layer(_ kind: LayerKind) -> LayerColors {
        switch kind {
        case .title, .animatedText:
            LayerColors(stroke: dynamic("#8443C4", "#C59AF5"), fill: dynamic("#EFE4FA", "#3A2B4D"), onSolid: dynamic("#FFFFFF", "#1C1C1E"))
        case .caption:
            LayerColors(stroke: dynamic("#0E8A91", "#55C6CC"), fill: dynamic("#DDF2F3", "#1C3A3C"), onSolid: dynamic("#FFFFFF", "#1C1C1E"))
        case .screen, .video:
            LayerColors(stroke: dynamic("#2E68C8", "#77A8FF"), fill: dynamic("#E2EBFA", "#21304A"), onSolid: dynamic("#FFFFFF", "#1C1C1E"))
        case .image:
            LayerColors(stroke: dynamic("#C0601E", "#F2A462"), fill: dynamic("#FBEADC", "#45301D"), onSolid: dynamic("#FFFFFF", "#1C1C1E"))
        case .sound, .music:
            LayerColors(stroke: dynamic("#2F8A35", "#74CC78"), fill: dynamic("#E0F1E0", "#203822"), onSolid: dynamic("#FFFFFF", "#1C1C1E"))
        }
    }

    /// The letter shown on inspector tiles and transcript anchor chips.
    static func letter(_ kind: LayerKind) -> String {
        switch kind {
        case .title: "T"
        case .caption: "C"
        case .screen, .video: "S"
        case .image: "I"
        case .animatedText: "A"
        case .sound, .music: "♪"
        }
    }

    // MARK: Sizes (handoff §1 and tokens.json "layout")
    static let toolbarHeight: CGFloat = 52
    static let transportHeight: CGFloat = 40
    static let transcriptHeaderHeight: CGFloat = 36
    static let timelineHeaderHeight: CGFloat = 32
    /// Below this transcript width, paragraph meta goes above the paragraph; above it, in a gutter.
    static let transcriptGutterBreakpoint: CGFloat = 560
    static let transcriptGutterWidth: CGFloat = 110

    /// Default pane sizes for the laptop layout; every split is resizable and remembered.
    enum Laptop {
        static let library: CGFloat = 248
        static let inspector: CGFloat = 288
        static let previewColumn: CGFloat = 540
        static let timeline: CGFloat = 262
    }

    /// Default pane sizes for a large external display (2560×1440 window).
    enum External {
        static let library: CGFloat = 300
        static let inspector: CGFloat = 340
        static let previewColumn: CGFloat = 1190
        static let timeline: CGFloat = 334
    }

    // MARK: Helpers
    static func dynamic(_ light: String, _ dark: String) -> NSColor {
        dynamic(light: NSColor(hex: light), dark: NSColor(hex: dark))
    }

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static func hex(_ s: String, alpha: CGFloat) -> NSColor { NSColor(hex: s).withAlphaComponent(alpha) }
}

extension NSColor {
    /// "#RRGGBB" → colour (sRGB).
    convenience init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    /// Shorthand for using a Theme colour in SwiftUI: `Color(Theme.accent)`.
    init(_ ns: NSColor) { self.init(nsColor: ns) }
}
