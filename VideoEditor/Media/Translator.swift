import Foundation
import Security
import EditorCore

/// Translates caption sentences with Claude (CAP-005, CAP-007).
///
/// There's no official Anthropic SDK for Swift, so this calls the Messages API directly
/// (`POST /v1/messages`) with URLSession. The reply is constrained to a JSON schema
/// (`output_config.format`), so it always parses: one English sentence per numbered input
/// sentence. Sentences are sent in batches with the whole stretch as context, so names and
/// terms stay consistent.
nonisolated struct Translator {
    let apiKey: String

    static let model = "claude-opus-5-5"
    /// USD per million tokens (input, output) for `model`, for the cost shown after a run (NFR-007).
    static let price = (input: 4.0, output: 20.0)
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
            case .noKey: "Add your Anthropic API key in Settings (⌘,) to translate."
            case .http(let code, let detail): "Translation failed (\(code)): \(detail)"
            case .refused: "Claude declined to translate this text."
            case .badReply: "Translation failed: the reply couldn't be read."
            }
        }
    }

    /// Translates `sentences` into `language`. Returns spoken text → translation.
    /// `progress` gets 0…1 after each batch.
    @concurrent
    func translate(_ sentences: [CaptionSentence], into language: Language,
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

    private func request(_ sentences: [String], into language: Language) async throws -> ([String], Double) {
        let numbered = sentences.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let prompt = """
        These are numbered sentences from the transcript of a YouTube video, in order. The speaker \
        talks mostly in Czech, sometimes in English. Translate each sentence into natural, spoken \
        \(language.name) for subtitles: keep the meaning and the tone, keep it short enough to read, \
        and keep names as they are. The transcript comes from speech recognition, so if a word looks \
        misheard, translate what was most likely said. A sentence already in \(language.name) is \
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
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 16000,
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": schema]],
            // If a safety classifier declines, the API retries on a suitable model itself.
            "fallbacks": "default",
            "messages": [["role": "user", "content": prompt]],
        ]

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        // Retry rate limits and server hiccups (429, 5xx, 529 overloaded) a few times.
        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return try parse(data, count: sentences.count) }
            let retryable = status == 429 || status >= 500
            attempt += 1
            if !retryable || attempt >= 4 {
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let message = (json?["error"] as? [String: Any])?["message"] as? String ?? "HTTP error"
                throw Failure.http(status, message)
            }
            let wait = Double((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? "") ?? pow(2, Double(attempt))
            try await Task.sleep(for: .seconds(wait))
        }
    }

    private func parse(_ data: Data, count: Int) throws -> ([String], Double) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badReply }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let usage = json["usage"] as? [String: Any]
        let input = Double(usage?["input_tokens"] as? Int ?? 0), output = Double(usage?["output_tokens"] as? Int ?? 0)
        let cost = (input * Self.price.input + output * Self.price.output) / 1_000_000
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

/// The Anthropic API key, kept in the login Keychain (never in the project or preferences).
/// The `ANTHROPIC_API_KEY` environment variable is used when no key is saved.
nonisolated enum APIKeyStore {
    private static let service = "VideoEditor.AnthropicAPIKey"

    static var key: String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
           let key = String(data: data, encoding: .utf8), !key.isEmpty {
            return key
        }
        let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]
        return env?.isEmpty == false ? env : nil
    }

    /// Saves the key (or removes it when empty).
    static func save(_ key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
