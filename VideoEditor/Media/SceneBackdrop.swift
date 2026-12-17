import CoreImage
import CoreImage.CIFilterBuiltins
import EditorCore

/// The picture behind a scene that's shown whole instead of filling the frame (REC-012): a
/// phone's tall screen, or a recorded window, centred in a landscape video. Drawn by the
/// compositor (off the main thread) for preview and export alike.
nonisolated enum SceneBackdrop {
    /// `background` at the canvas's size. `picture` is the scene's own frame (for "blurred").
    static func image(_ background: SceneBackground, picture: CIImage, canvas: CGSize) -> CIImage {
        let rect = CGRect(origin: .zero, size: canvas)
        switch background {
        case .black:
            return CIImage(color: .black).cropped(to: rect)
        case .colour(let hex):
            return CIImage(color: CIColor(cgColor: CaptionRenderer.color(hex))).cropped(to: rect)
        case .paper:
            return paper(canvas)
        case .blurred:
            // The frame enlarged to fill, blurred heavily and dimmed a little so the sharp
            // picture in front stands out. (Core Image blurs a big radius on a smaller copy,
            // so this stays cheap.)
            let filled = VideoCompositor.fill(picture, canvas: canvas, zoom: 1, center: CGPoint(x: 0.5, y: 0.5))
            let blurred = filled.clampedToExtent().applyingGaussianBlur(sigma: canvas.width / 40).cropped(to: rect)
            let dim = CIFilter.colorControls()
            dim.inputImage = blurred
            dim.brightness = -0.12
            dim.saturation = 1.1
            return (dim.outputImage ?? blurred).cropped(to: rect)
        }
    }

    // MARK: Paper

    private static let lock = NSLock()
    nonisolated(unsafe) private static var papers: [String: CIImage] = [:]

    /// A light grey paper: soft blotches, fine grain and a few darker flecks. Made once per
    /// frame size, pixel by pixel, from a fixed sequence of random numbers, so it's the same
    /// every time (preview and export match).
    static func paper(_ canvas: CGSize) -> CIImage {
        let key = "\(Int(canvas.width))x\(Int(canvas.height))"
        lock.lock(); defer { lock.unlock() }
        if let made = papers[key] { return made }
        let w = max(1, Int(canvas.width)), h = max(1, Int(canvas.height))
        var random = SeededRandom(seed: 7)
        // Blotches: random values on a coarse grid (every 24 pixels), blended smoothly between.
        let cell = 24, gw = w / cell + 2, gh = h / cell + 2
        let blotches = (0..<(gw * gh)).map { _ in random.next() }
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let gy = Double(y) / Double(cell), y0 = Int(gy), fy = gy - Double(y0)
            for x in 0..<w {
                let gx = Double(x) / Double(cell), x0 = Int(gx), fx = gx - Double(x0)
                let a = blotches[y0 * gw + x0], b = blotches[y0 * gw + x0 + 1]
                let c = blotches[(y0 + 1) * gw + x0], d = blotches[(y0 + 1) * gw + x0 + 1]
                let blotch = (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
                var v = 0.885 + (blotch - 0.5) * 0.03 + (random.next() - 0.5) * 0.045
                if random.next() < 0.0004 { v -= 0.3 + random.next() * 0.25 }      // a fleck
                let byte = UInt8(max(0, min(255, v * 255)))
                let i = (y * w + x) * 4
                pixels[i] = byte; pixels[i + 1] = byte; pixels[i + 2] = UInt8(max(0, Int(byte) - 2))
            }
        }
        let made: CIImage
        if let provider = CGDataProvider(data: Data(pixels) as CFData),
           let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
            made = CIImage(cgImage: image)
        } else {
            made = CIImage(color: CIColor(red: 0.885, green: 0.885, blue: 0.88)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        papers[key] = made
        return made
    }
}

/// Random numbers 0..<1 from a fixed starting point (the same sequence every run).
nonisolated struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> Double {
        // xorshift64*: fast and good enough for texture.
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        return Double((state &* 2685821657736338717) >> 11) / Double(1 << 53)
    }
}
