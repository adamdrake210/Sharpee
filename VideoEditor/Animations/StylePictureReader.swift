import AppKit
import EditorCore

/// Style from a picture (ANIM-002): sends a screenshot (an app, a website, a logo) to the AI,
/// which suggests colours, a font from those installed, a background, the motion and notes.
/// The style editor fills its form with them to check before saving. Uses the main model.
nonisolated struct StylePictureReader {
    let apiKey: String
    /// Where the request goes instead of the provider's API (tests); nil = the API.
    var endpoint: URL? = nil
    var provider: AIProvider = .chosen

    enum Failure: LocalizedError {
        case notAPicture, badReply
        var errorDescription: String? {
            switch self {
            case .notAPicture: "That file isn't a picture."
            case .badReply: "The AI couldn't make a style from that picture. Try another one."
            }
        }
    }

    /// The picture as PNG, at most 1,500 pixels on its long side (big enough to read the
    /// colours and lettering, small enough to send cheaply).
    static func png(_ image: NSImage, longest: CGFloat = 1500) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, longest / CGFloat(max(cg.width, cg.height)))
        let w = max(1, Int(CGFloat(cg.width) * scale)), h = max(1, Int(CGFloat(cg.height) * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }

    /// The suggested style (named from the picture) and what asking cost (USD; 0 with OpenAI).
    func read(_ image: NSImage, hint: String = "", fonts: [String]) async throws -> (style: AnimationStyle, cost: Double) {
        guard let png = Self.png(image) else { throw Failure.notAPicture }
        let content: [[String: Any]] = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]],
            ["type": "text", "text": StyleFromPicture.user(fonts: fonts, hint: hint)],
        ]
        let body = ([
            "model": AssistantClient.model(for: provider),
            "max_tokens": 8000,
            "system": StyleFromPicture.system,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": StyleFromPicture.schema]],
            "messages": [["role": "user", "content": content]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields(for: provider)) { a, _ in a }
        let data = try await AssistantClient(apiKey: apiKey, provider: provider, endpoint: endpoint)
            .send(try JSONSerialization.data(withJSONObject: body), beta: AssistantClient.fallbackBeta(for: provider), timeout: 120)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["stop_reason"] as? String != "refusal" else { throw Failure.badReply }
        let text = (json["content"] as? [[String: Any]] ?? []).first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        guard let style = StyleFromPicture.parse(text, fonts: fonts) else { throw Failure.badReply }
        return (style, AssistantClient.cost(json["usage"] as? [String: Any], provider: provider))
    }
}
