import SwiftUI
import EditorCore

/// The timeline header (handoff §3.5, 32 pt): title, Split, Snapping, the cut/gap counter,
/// the visible range and the zoom slider.
struct TimelineHeaderBar: View {
    let session: EditorSession
    @Bindable var viewport: TimelineViewport

    var body: some View {
        let focused = session.focusedPane == .timeline
        HStack(spacing: 4) {
            Text("Timeline")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(focused ? Color(Theme.accent) : Color(Theme.label))
                .frame(width: 112, alignment: .leading)

            HeaderIconButton(symbol: "scissors", label: "Split (S): the scene, or the selected take, sound or voiceover") { session.splitAtPlayhead() }

            // SF Symbols has no "magnet" on this macOS, so the icon is drawn (MagnetIcon below).
            HeaderIconButton(symbol: nil, label: viewport.snapping ? "Snapping on" : "Snapping off",
                             isOn: viewport.snapping) { viewport.snapping.toggle() }

            cutCounter

            Spacer(minLength: 8)

            Text("\(Timecode.string(viewport.visibleStart, decimals: 0)) – \(Timecode.string(viewport.visibleEnd, decimals: 0))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(Theme.secondaryLabel))
                .padding(.trailing, 8)

            Button { viewport.setZoomLevel(viewport.zoomLevel - 0.1, around: session.playhead) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom out")

            Slider(value: Binding(get: { viewport.zoomLevel },
                                  set: { viewport.setZoomLevel($0, around: session.playhead) }),
                   in: 0...1)
                .controlSize(.mini)
                .frame(width: 120)
                .accessibilityLabel("Timeline zoom")

            Button { viewport.setZoomLevel(viewport.zoomLevel + 0.1, around: session.playhead) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom in")
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.secondaryLabel))
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: Theme.timelineHeaderHeight)
        .background(Color(Theme.contentBackground))
        // Focus indication (handoff §7): the bottom rule turns accent when the timeline has
        // keyboard focus.
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(focused ? Color(Theme.accent).opacity(0.7) : Color(Theme.separatorSubtle))
                .frame(height: focused ? 2 : 1)
        }
    }

    /// "▌4 cuts · 2 gaps": clicking jumps to the next one (as ⌥→ does).
    private var cutCounter: some View {
        // Reading scriptTokens/resolved here makes the header update after each edit.
        let (cuts, gaps) = session.timelineCutsAndGaps
        let text = "\(cuts.count) \(cuts.count == 1 ? "cut" : "cuts") · \(gaps.count) \(gaps.count == 1 ? "gap" : "gaps")"
        return Button { session.jumpToNextCutOrGap() } label: {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(Color(Theme.cutMarker)).frame(width: 3, height: 12)
                Text(text)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Jump to the next cut or gap (⌥→ / ⌥←)")
        .accessibilityLabel("\(text). Jump to previous or next cut (⌥← / ⌥→)")
    }
}

/// A 28×24 icon button. When `isOn`, it gets the accent tint and an accentFill background.
private struct HeaderIconButton: View {
    /// SF Symbol name; nil draws the magnet.
    let symbol: String?
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 13))
                } else {
                    MagnetIcon()
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 15, height: 15)
                }
            }
                .foregroundStyle(isOn ? Color(Theme.accent) : Color(Theme.secondaryLabel))
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? Color(Theme.accentFill) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The snapping icon from the mockup: a horseshoe magnet (a U with two pole lines),
/// drawn on a 16×16 grid.
private struct MagnetIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(3.5, 2.5))
        path.addLine(to: p(3.5, 7.75))
        // Bottom of the U: a half circle of radius 4.5 centred at (8, 7.75).
        path.addArc(center: p(8, 7.75), radius: 4.5 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        path.addLine(to: p(12.5, 2.5))
        path.move(to: p(3.5, 5)); path.addLine(to: p(6, 5))
        path.move(to: p(10, 5)); path.addLine(to: p(12.5, 5))
        return path
    }
}
