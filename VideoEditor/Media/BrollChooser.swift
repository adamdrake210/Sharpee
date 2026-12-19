import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Picks the B-roll clip for a cut-away by looking at it (add_broll): Claude gets a still from
/// each candidate, numbered, with what the speaker says over that stretch and the shot wanted,
/// and answers with the number that fits best, or 0 if none does (a poor cut-away is worse than
/// none). Tags alone picked a bird for "phone scrolling"; the stills fix that.
///
/// The stills are shrunk to 384 pixels wide first, so eight of them cost about a cent.
struct BrollChooser {
    let apiKey: String

    /// The number chosen (1-based; nil for none), Claude's reason, and the cost in USD.
    struct Choice: Equatable {
        let index: Int?
        let reason: String
        let cost: Double
    }

    /// A candidate as sent: its still (JPEG) and a line about it.
    struct Candidate {
        let still: Data
        let about: String
    }

    /// The candidates for a stretch of `seconds`: clips in the frame's shape that are long
    /// enough (else any in that shape), best first, at most `limit`.
    static func candidates(_ results: [BrollSearch.Result], seconds: Double, portrait: Bool, limit: Int = 8) -> [BrollSearch.Result] {
        let shaped = results.filter { $0.bestFile() != nil && $0.thumbnailURL != nil && $0.isPortrait == portrait }
        let long = shaped.filter { $0.duration >= seconds }
        return Array((long.isEmpty ? shaped : long).prefix(limit))
    }

    /// Downloads and shrinks each clip's still. Clips whose still won't load are left out
    /// (nil in their place, so the numbers still match `clips`).
    static func stills(for clips: [BrollSearch.Result]) async -> [Data?] {
        let urls = clips.map(\.thumbnailURL)
        return await withTaskGroup(of: (Int, Data?).self) { group in
            for (i, url) in urls.enumerated() {
                group.addTask {
                    guard let url, let (data, _) = try? await URLSession.shared.data(from: url) else { return (i, nil) }
                    return (i, shrink(data))
                }
            }
            var out = [Data?](repeating: nil, count: clips.count)
            for await (i, data) in group { out[i] = data }
            return out
        }
    }

    /// The image made at most 384 pixels on its long side, as JPEG (ImageIO's thumbnail maker
    /// does the scaling without decoding the full image).
    nonisolated static func shrink(_ data: Data, maxPixels: Int = 384) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Asks Claude which candidate fits. `said`: the speaker's words over the stretch (and a
    /// little around it); `shot`: what the edit asked for.
    func choose(_ candidates: [Candidate], shot: String, said: String, portrait: Bool) async throws -> Choice {
        let data = try await AssistantClient(apiKey: apiKey).send(
            try JSONSerialization.data(withJSONObject: Self.body(candidates, shot: shot, said: said, portrait: portrait)),
            beta: AssistantClient.fallbackBeta, timeout: 120)
        return try Self.parse(data, count: candidates.count)
    }

    static func body(_ candidates: [Candidate], shot: String, said: String, portrait: Bool) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": """
            You're choosing a B-roll cut-away for a YouTube video (\(portrait ? "an upright Short" : "a wide 16:9 video")). \
            It plays full-frame over the speaker for a few seconds while they keep talking. Over that stretch they say:
            "\(said)"
            The editor asked for a shot of: \(shot)

            Below are \(candidates.count) stock clips, numbered, each as one still frame with a note. Pick the one that \
            best illustrates what they're saying and looks good: natural, real footage, well lit, not cheesy or obviously \
            staged, no text, logos or watermarks, nothing that contradicts their words. Answer 0 if none truly fits: a \
            poor or off-topic cut-away is worse than none. Give a short reason (one sentence).
            """]]
        for (i, c) in candidates.enumerated() {
            content.append(["type": "text", "text": "Clip \(i + 1): \(c.about)"])
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                                        "data": c.still.base64EncodedString()]])
        }
        let schema: [String: Any] = [
            "type": "object",
            "properties": ["clip": ["type": "integer"], "reason": ["type": "string"]],
            "required": ["clip", "reason"],
            "additionalProperties": false,
        ]
        return ([
            "model": AssistantClient.model,
            "max_tokens": 4000,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": content]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields) { a, _ in a }
    }

    /// Reads the reply: a number out of range counts as "none".
    static func parse(_ data: Data, count: Int) throws -> Choice {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AssistantClient.Failure.badReply }
        let cost = AssistantClient.cost(json["usage"] as? [String: Any])
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let n = reply["clip"] as? Int else { throw AssistantClient.Failure.badReply }
        return Choice(index: (1...max(1, count)).contains(n) && count > 0 ? n : nil,
                      reason: reply["reason"] as? String ?? "", cost: cost)
    }
}
