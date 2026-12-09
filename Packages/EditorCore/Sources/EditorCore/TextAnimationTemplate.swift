import Foundation

/// A named way for titles to come in and go out (CAP-008, LIB-009): an In and an Out
/// animation, kept in the library so the same movement can be reused in every project.
/// A title keeps its own copy (`Item.animateIn` / `animateOut`), so changing or deleting a
/// template never changes videos already made.
public struct TextAnimationTemplate: Codable, Sendable, Hashable {
    public var name: String
    /// nil = the title just appears (or just goes).
    public var animateIn: TextAnimation?
    public var animateOut: TextAnimation?

    public init(name: String, in animateIn: TextAnimation?, out animateOut: TextAnimation?) {
        self.name = name
        self.animateIn = animateIn
        self.animateOut = animateOut
    }

    /// Whether a title with this In and Out moves like this template.
    public func matches(in a: TextAnimation?, out b: TextAnimation?) -> Bool {
        animateIn == a && animateOut == b
    }

    /// "Pop in · Fade out", "Fade in", "No animation".
    public static func describe(in a: TextAnimation?, out b: TextAnimation?) -> String {
        switch (a, b) {
        case (nil, nil): "No animation"
        case (let a?, nil): "\(a.name) in"
        case (nil, let b?): "\(b.name) out"
        case (let a?, let b?): "\(a.name) in · \(b.name) out"
        }
    }

    public var summary: String { Self.describe(in: animateIn, out: animateOut) }

    /// The ones the app comes with: each animation in, mostly fading out.
    public static let builtIn: [TextAnimationTemplate] = [
        TextAnimationTemplate(name: "Pop", in: .pop, out: .fade),
        TextAnimationTemplate(name: "Fade", in: .fade, out: .fade),
        TextAnimationTemplate(name: "Slide up", in: .slide, out: .slide),
        TextAnimationTemplate(name: "Drop down", in: .drop, out: .fade),
        TextAnimationTemplate(name: "Slide from left", in: .slideLeft, out: .slideLeft),
        TextAnimationTemplate(name: "Slide from right", in: .slideRight, out: .slideRight),
        TextAnimationTemplate(name: "Zoom", in: .zoom, out: .fade),
        TextAnimationTemplate(name: "Blur", in: .blur, out: .blur),
        TextAnimationTemplate(name: "Typewriter", in: .typewriter, out: .fade),
        TextAnimationTemplate(name: "None", in: nil, out: nil),
    ]

    public static func builtIn(named name: String) -> TextAnimationTemplate? { builtIn.first { $0.name == name } }
}
