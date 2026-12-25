import Foundation
import Security
import EditorCore

/// Translates caption sentences with Claude (CAP-005, CAP-007).
///
/// Requests go through `AssistantClient` (the Messages API). The reply is constrained to a JSON schema
/// (`output_config.format`), so it always parses: one translated sentence per numbered input
/// sentence. Sentences are sent in batches with the whole stretch as context, so names and
/// terms stay consistent.
nonisolated struct Translator {
    let apiKey: String

    /// Sentences per request: keeps each reply well inside `max_tokens`.
    static let batchSize = 60

    struct Result: Sendable {
        var translations: [String: String]
        var cost: Double
    }

    enum Failure: LocalizedError {
        case noKey, http(Int, String), refused, badReply
        var errorDescription: String? {
            switch self {
            case .noKey: "Add your \(AIProvider.chosen.name) API key in Settings (⌘,) ▸ API Keys to translate."
            case .http(let code, let detail): "Translation failed (\(code)): \(detail)"
            case .refused: "The AI declined to translate this text."
            case .badReply: "Translation failed: the reply couldn't be read."
            }
        }
    }

    /// Translates `sentences` into `language`. Returns spoken text → translation.
    /// `progress` gets 0…1 after each batch.
    @concurrent
    func translate(_ sentences: [CaptionSentence], into language: Language,
                   progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        try await translate(sentences, intoNamed: language.name, progress: progress)
    }

    /// The same, into any language by name ("Spanish"), e.g. for subtitle files.
    @concurrent
    func translate(_ sentences: [CaptionSentence], intoNamed language: String,
                   progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        var out: [String: String] = [:]
        var cost = 0.0
        let unique = Array(NSOrderedSet(array: sentences.map(\.text))) as! [String]
        var start = 0
        while start < unique.count {
            try Task.checkCancellation()
            let batch = Array(unique[start..<min(unique.count, start + Self.batchSize)])
            let (texts, batchCost) = try await request(batch, into: language)
            for (source, english) in zip(batch, texts) where !english.isEmpty { out[source] = english }
            cost += batchCost
            start += batch.count
            progress(Double(start) / Double(unique.count))
        }
        return Result(translations: out, cost: cost)
    }

    // MARK: The API call

    private func request(_ sentences: [String], into language: String) async throws -> ([String], Double) {
        let numbered = sentences.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let prompt = """
        These are numbered sentences from the transcript of a YouTube video, in order. The speaker \
        may switch between languages. Translate each sentence into natural, spoken \
        \(language) for subtitles: keep the meaning and the tone, keep it short enough to read, \
        and keep names as they are. The transcript comes from speech recognition, so if a word looks \
        misheard, translate what was most likely said. A sentence already in \(language) is \
        returned unchanged. Return exactly one translation per input sentence, with the same numbers.

        \(numbered)
        """
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "translations": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": ["number": ["type": "integer"], "text": ["type": "string"]],
                        "required": ["number", "text"],
                        "additionalProperties": false,
                    ],
                ],
            ],
            "required": ["translations"],
            "additionalProperties": false,
        ]
        // If a safety classifier declines, the API retries on a suitable model itself.
        let body = ([
            "model": AssistantClient.model,
            "max_tokens": 16000,
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": prompt]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields) { a, _ in a }

        let data: Data
        do {
            data = try await AssistantClient(apiKey: apiKey).send(try JSONSerialization.data(withJSONObject: body),
                                                                  beta: AssistantClient.fallbackBeta, timeout: 300)
        } catch AssistantClient.Failure.http(let status, let message) {
            throw Failure.http(status, message)
        }
        return try parse(data, count: sentences.count)
    }

    private func parse(_ data: Data, count: Int) throws -> ([String], Double) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badReply }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let cost = AssistantClient.cost(json["usage"] as? [String: Any])
        // The answer is the text block (thinking blocks come first and are empty).
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let items = reply["translations"] as? [[String: Any]] else { throw Failure.badReply }
        var texts = Array(repeating: "", count: count)
        for item in items {
            if let n = item["number"] as? Int, (1...count).contains(n), let t = item["text"] as? String {
                texts[n - 1] = t.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (texts, cost)
    }
}

/// The AI providers' API keys, kept in the login Keychain (never in the project or
/// preferences). The `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` environment variables are used
/// when no key is saved.
nonisolated enum APIKeyStore {
    /// The key for the provider chosen in Settings (`AIProvider.chosen`): what every AI
    /// feature uses. Nil when that provider has no key.
    static var key: String? { key(for: .chosen) }

    static func key(for provider: AIProvider) -> String? {
        if let key = Keychain.read(service(provider)) { return key }
        let env = ProcessInfo.processInfo.environment[provider == .openAI ? "OPENAI_API_KEY" : "ANTHROPIC_API_KEY"]
        return env?.isEmpty == false ? env : nil
    }

    /// Saves a provider's key (or removes it when empty).
    static func save(_ key: String, for provider: AIProvider) { Keychain.save(service(provider), key) }

    private static func service(_ provider: AIProvider) -> String {
        provider == .openAI ? "VideoEditor.OpenAIAPIKey" : "VideoEditor.AnthropicAPIKey"
    }
}
