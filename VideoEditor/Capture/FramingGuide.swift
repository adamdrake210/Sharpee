import SwiftUI

/// A dashed head-and-shoulders outline over the camera preview, so you can line yourself up in
/// the middle of the picture before recording. Only drawn on screen; never recorded.
struct FramingGuide: View {
    var body: some View {
        GeometryReader { geo in
            // The figure is 84% of the preview's height, standing on the bottom edge, centred.
            let height = geo.size.height * 0.84
            let width = height * 0.85
            let box = CGRect(x: (geo.size.width - width) / 2, y: geo.size.height - height, width: width, height: height)
            ZStack {
                // A dark copy underneath keeps the white line visible on a light background.
                Silhouette(box: box).stroke(.black.opacity(0.35), style: StrokeStyle(lineWidth: 4, dash: [8, 6]))
                Silhouette(box: box).stroke(.white.opacity(0.75), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                // A short line down the middle, above the head, to check you're centred.
                Path { p in
                    p.move(to: CGPoint(x: geo.size.width / 2, y: 0))
                    p.addLine(to: CGPoint(x: geo.size.width / 2, y: max(0, box.minY - 6)))
                }
                .stroke(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The outline itself: a head and the neck and shoulders below it, drawn in `box`.
/// Points are given as fractions of the box (0…1 across, 0…1 down) to keep it easy to tweak.
private struct Silhouette: Shape {
    let box: CGRect

    func path(in _: CGRect) -> Path {
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }
        var p = Path()
        // Head: an oval at the top.
        p.addEllipse(in: CGRect(origin: pt(0.34, 0.0), size: CGSize(width: box.width * 0.32, height: box.height * 0.40)))
        // Left side: neck, then the shoulder curving out and down to the bottom edge.
        p.move(to: pt(0.43, 0.38))
        p.addLine(to: pt(0.42, 0.50))
        p.addQuadCurve(to: pt(0.12, 0.64), control: pt(0.24, 0.53))
        p.addQuadCurve(to: pt(0.02, 1.0), control: pt(0.03, 0.68))
        // Right side: the same, mirrored.
        p.move(to: pt(0.57, 0.38))
        p.addLine(to: pt(0.58, 0.50))
        p.addQuadCurve(to: pt(0.88, 0.64), control: pt(0.76, 0.53))
        p.addQuadCurve(to: pt(0.98, 1.0), control: pt(0.97, 0.68))
        return p
    }
}
