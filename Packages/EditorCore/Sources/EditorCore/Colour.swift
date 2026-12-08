import Foundation

/// Colour adjustment for a scene (FX-002): white balance, exposure, contrast and saturation,
/// mainly to give every recording a neutral, balanced look. All zero = unchanged.
///
/// The numbers are what the inspector's sliders show. The compositor turns them into Core
/// Image filters (`channelGains` for white balance, then exposure, contrast and saturation).
public struct ColorAdjust: Codable, Sendable, Hashable {
    /// Warmer (positive, more orange) or cooler (negative, more blue), −1…1.
    public var temperature: Double = 0
    /// More magenta (positive) or more green (negative), −1…1.
    public var tint: Double = 0
    /// Brighter or darker, in stops (+1 = twice the light), −2…2.
    public var exposure: Double = 0
    /// More (positive) or less contrast, −1…1 (±50%).
    public var contrast: Double = 0
    /// More (positive) or less colour, −1…1 (−1 = black and white).
    public var saturation: Double = 0

    public init(temperature: Double = 0, tint: Double = 0, exposure: Double = 0, contrast: Double = 0, saturation: Double = 0) {
        self.temperature = temperature; self.tint = tint; self.exposure = exposure
        self.contrast = contrast; self.saturation = saturation
    }

    public static let unitRange = -1.0...1.0
    public static let exposureRange = -2.0...2.0

    /// Every value within its range.
    public var clamped: ColorAdjust {
        func unit(_ v: Double) -> Double { min(1, max(-1, v)) }
        return ColorAdjust(temperature: unit(temperature), tint: unit(tint),
                           exposure: min(Self.exposureRange.upperBound, max(Self.exposureRange.lowerBound, exposure)),
                           contrast: unit(contrast), saturation: unit(saturation))
    }

    /// Nothing changed (stored as no adjustment at all).
    public var isNeutral: Bool { self == ColorAdjust() }

    // MARK: White balance

    /// How strongly the sliders move the colour channels: at full temperature, red and blue
    /// are each pushed e^±0.25 (about ±28%) apart.
    static let temperatureStrength = 0.25
    static let tintStrength = 0.25

    /// White balance as a gain for each colour channel (linear light), keeping the brightness
    /// the same (Rec.709 luminance weights). Temperature trades red against blue; tint trades
    /// green against red and blue together.
    public var channelGains: (red: Double, green: Double, blue: Double) {
        let t = temperature * Self.temperatureStrength, m = tint * Self.tintStrength
        var r = exp(t + m / 2), g = exp(-m), b = exp(-t + m / 2)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r /= luminance; g /= luminance; b /= luminance
        return (r, g, b)
    }

    // MARK: Neutralise

    /// One-click "Neutralise", from the average colour of a few of the picture's frames
    /// (linear light, 0…1):
    /// - a white balance that moves the average colour most of the way to grey ("grey world").
    ///   Not all the way, and limited: a scene that really is mostly one colour (trees through
    ///   a window, a green wall) would otherwise be pushed too far the other way;
    /// - an exposure only for a picture that's clearly too dark or too bright. A bright room
    ///   or a dim evening shot within the normal range is left as it is (bringing every
    ///   picture to the same average made a bright, window-lit scene look underexposed).
    /// Small corrections are skipped; contrast and saturation are left alone.
    public static func neutralising(averageRed r: Double, green g: Double, blue b: Double) -> ColorAdjust {
        let tiny = 1e-4
        let (lr, lg, lb) = (log(max(r, tiny)), log(max(g, tiny)), log(max(b, tiny)))
        // Gains that make the average grey are 1/r, 1/g, 1/b (up to brightness). In the
        // channelGains model: ln(red gain) − ln(blue gain) = 2·t·strength, and
        // (ln red + ln blue)/2 − ln green = 1.5·m·strength.
        var temperature = whiteBalanceShare * (lb - lr) / (2 * temperatureStrength)
        var tint = whiteBalanceShare * (lg - (lr + lb) / 2) / (1.5 * tintStrength)
        temperature = abs(temperature) < 0.03 ? 0 : min(0.8, max(-0.8, temperature))
        tint = abs(tint) < 0.03 ? 0 : min(0.8, max(-0.8, tint))
        // Exposure: an average brightness (linear) below `normalBrightness` is brought up to
        // its lower end, above it down to its upper end.
        let luminance = max(0.2126 * r + 0.7152 * g + 0.0722 * b, tiny)
        var exposure = 0.0
        if luminance < normalBrightness.lowerBound { exposure = log2(normalBrightness.lowerBound / luminance) }
        if luminance > normalBrightness.upperBound { exposure = log2(normalBrightness.upperBound / luminance) }
        exposure = abs(exposure) < 0.15 ? 0 : min(1.5, max(-1, exposure))
        return ColorAdjust(temperature: round2(temperature), tint: round2(tint), exposure: round2(exposure))
    }

    /// How much of the way to grey Neutralise moves the average colour.
    static let whiteBalanceShare = 0.7
    /// Average brightness (linear light) that counts as normally exposed: about 35–60% grey
    /// as displayed.
    static let normalBrightness = 0.10...0.32

    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
