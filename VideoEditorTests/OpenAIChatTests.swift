import Foundation
import Testing
@testable import VideoEditor

/// OpenAI support: Messages API requests turned into Chat Completions ones and the replies
/// turned back, so the app's AI features work unchanged with an OpenAI model.
@MainActor @Suite(.serialized) struct OpenAIChatTests {
    /// A tool-use conversation as the command bar's assistant writes it: system prompt, tools,
    /// a first instruction, Claude-shaped assistant turn with thinking and a tool call, and the
    /// tool's result (one failed).
    @Test func aToolConversationBecomesChatMessages() throws {
        let body: [String: Any] = [
            "model": "gpt-test", "max_tokens": 16000, "system": "You edit videos.",
            "output_config": ["effort": "low"], "cache_control": ["type": "ephemeral"], "fallbacks": "default",
            "tools": [["name": "get_overview", "description": "The project", "input_schema": ["type": "object", "properties": [String: Any]()]]],
            "messages": [
                ["role": "user", "content": "Instruction: add a title"],
                ["role": "assistant", "content": [
                    ["type": "thinking", "thinking": ""],
                    ["type": "text", "text": "Looking first."],
                    ["type": "tool_use", "id": "call_1", "name": "get_overview", "input": ["detail": true]],
                    ["type": "tool_use", "id": "call_2", "name": "add_title", "input": [String: Any]()],
                ]],
                ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": "call_1", "content": "1 video"],
                    ["type": "tool_result", "tool_use_id": "call_2", "content": "No such word", "is_error": true],
                ]],
            ],
        ]
        let out = OpenAIChat.request(body)
        #expect(out["model"] as? String == "gpt-test")
        #expect(out["max_completion_tokens"] as? Int == 16000)
        #expect(out["reasoning_effort"] as? String == "low")
        #expect(out["cache_control"] == nil && out["fallbacks"] == nil && out["max_tokens"] == nil)
        let tool = try #require((out["tools"] as? [[String: Any]])?.first)
        #expect(tool["type"] as? String == "function")
        #expect((tool["function"] as? [String: Any])?["name"] as? String == "get_overview")

        let messages = try #require(out["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "tool"])
        #expect(messages[0]["content"] as? String == "You edit videos.")
        #expect(messages[2]["content"] as? String == "Looking first.")       // thinking dropped
        let calls = try #require(messages[2]["tool_calls"] as? [[String: Any]])
        #expect(calls.map { $0["id"] as? String } == ["call_1", "call_2"])
        #expect((calls[0]["function"] as? [String: Any])?["arguments"] as? String == #"{"detail":true}"#)
        #expect(messages[3]["tool_call_id"] as? String == "call_1" && messages[3]["content"] as? String == "1 video")
        #expect(messages[4]["content"] as? String == "Error: No such word")
    }

    /// Structured replies (translations, B-roll choice, skill rewrite) ask for a strict JSON
    /// schema, and pictures (B-roll stills) go as data URLs.
    @Test func schemasAndPicturesCarryOver() throws {
        let schema: [String: Any] = ["type": "object", "properties": ["clip": ["type": "integer"]],
                                     "required": ["clip"], "additionalProperties": false]
        let out = OpenAIChat.request([
            "model": "gpt-test", "max_tokens": 4000,
            "output_config": ["effort": "max", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": [
                ["type": "text", "text": "Clip 1"],
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "QUJD"]],
            ]]],
        ])
        #expect(out["reasoning_effort"] as? String == "high")                  // OpenAI's top level
        let format = try #require(out["response_format"] as? [String: Any])
        let json = try #require(format["json_schema"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema" && json["strict"] as? Bool == true)
        #expect((json["schema"] as? [String: Any])?["required"] as? [String] == ["clip"])
        let parts = try #require((out["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(parts[0]["text"] as? String == "Clip 1")
        #expect((parts[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/jpeg;base64,QUJD")
    }

    @Test func repliesComeBackInTheMessagesShape() throws {
        let toolReply = OpenAIChat.reply([
            "choices": [["finish_reason": "tool_calls", "message": [
                "role": "assistant", "content": "Adding it.",
                "tool_calls": [["id": "call_9", "type": "function",
                                "function": ["name": "add_title", "arguments": #"{"text":"Hi"}"#]]],
            ]]],
            "usage": ["prompt_tokens": 1000, "completion_tokens": 40, "prompt_tokens_details": ["cached_tokens": 800]],
        ])
        #expect(toolReply["stop_reason"] as? String == "tool_use")
        let content = try #require(toolReply["content"] as? [[String: Any]])
        #expect(content[0]["text"] as? String == "Adding it.")
        #expect(content[1]["type"] as? String == "tool_use" && content[1]["id"] as? String == "call_9")
        #expect((content[1]["input"] as? [String: Any])?["text"] as? String == "Hi")
        let usage = try #require(toolReply["usage"] as? [String: Any])
        #expect(usage["input_tokens"] as? Int == 200 && usage["cache_read_input_tokens"] as? Int == 800)
        #expect(usage["output_tokens"] as? Int == 40)

        let done = OpenAIChat.reply(["choices": [["finish_reason": "stop", "message": ["content": "Done."]]]])
        #expect(done["stop_reason"] as? String == "end_turn")
        let cut = OpenAIChat.reply(["choices": [["finish_reason": "length", "message": ["content": "…"]]]])
        #expect(cut["stop_reason"] as? String == "max_tokens")
        let refused = OpenAIChat.reply(["choices": [["finish_reason": "stop", "message": ["content": NSNull(), "refusal": "I can't help with that."]]]])
        #expect(refused["stop_reason"] as? String == "refusal")
    }

    /// The model list keeps the chat models, newest first, and leaves out the rest.
    @Test func onlyChatModelsAreListed() {
        let list: [String: Any] = ["data": [
            ["id": "gpt-old", "created": 100], ["id": "gpt-new", "created": 300], ["id": "o4-mini", "created": 200],
            ["id": "text-embedding-3-large", "created": 400], ["id": "whisper-1", "created": 400],
            ["id": "gpt-audio", "created": 500], ["id": "gpt-image-1", "created": 500], ["id": "tts-1", "created": 500],
            ["id": "gpt-realtime", "created": 500], ["id": "gpt-new-pro", "created": 500], ["id": "dall-e-3", "created": 500],
        ]]
        #expect(OpenAIChat.chatModels(list) == ["gpt-new", "o4-mini", "gpt-old"])
    }

    /// The whole trip through `AssistantClient`: an OpenAI request with the key as a bearer
    /// token, and the reply read like a Messages API one. A model that refuses
    /// `reasoning_effort` is asked again without it.
    @Test func theClientTalksToOpenAI() async throws {
        OpenAIStub.requests = []
        OpenAIStub.refuseEffort = true
        URLProtocol.registerClass(OpenAIStub.self)
        defer { URLProtocol.unregisterClass(OpenAIStub.self) }
        let client = AssistantClient(apiKey: "sk-test", provider: .openAI, endpoint: URL(string: "https://openai.stub/v1/chat/completions"))
        let body = try JSONSerialization.data(withJSONObject: [
            "model": "gpt-test", "max_tokens": 100, "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": "Hi"]],
        ])
        let reply = try #require(try JSONSerialization.jsonObject(with: try await client.send(body)) as? [String: Any])
        #expect(reply["stop_reason"] as? String == "end_turn")
        #expect((reply["content"] as? [[String: Any]])?.first?["text"] as? String == "Hello.")
        #expect(OpenAIStub.requests.count == 2)
        #expect(OpenAIStub.requests.allSatisfy { $0.auth == "Bearer sk-test" })
        #expect(OpenAIStub.requests[0].body["reasoning_effort"] as? String == "low")
        #expect(OpenAIStub.requests[1].body["reasoning_effort"] == nil)

        // Without a model chosen, it says so instead of sending.
        let noModel = try JSONSerialization.data(withJSONObject: ["model": "", "messages": [[String: Any]]()])
        await #expect(throws: AssistantClient.Failure.self) { try await client.send(noModel) }
        #expect(OpenAIStub.requests.count == 2)
    }

    /// The provider decides the model id, the fallbacks (Claude only) and whether costs are
    /// known. (Asked for a provider directly: the setting is shared with suites running alongside.)
    @Test func theProviderDecidesModelFallbacksAndCost() {
        let defaults = UserDefaults.app
        defer { defaults.removeObject(forKey: OpenAIChat.modelKey) }
        #expect(AssistantClient.model(for: .openAI) == "")                     // none chosen yet
        defaults.set("gpt-test", forKey: OpenAIChat.modelKey)
        #expect(AssistantClient.model(for: .openAI) == "gpt-test")
        #expect(AssistantClient.model(for: .anthropic).hasPrefix("claude-"))
        #expect(AssistantClient.fallbackFields(for: .openAI).isEmpty && AssistantClient.fallbackBeta(for: .openAI) == nil)
        let usage: [String: Any] = ["input_tokens": 1_000_000, "output_tokens": 1_000_000]
        #expect(AssistantClient.cost(usage, provider: .openAI) == 0)
        #expect(AssistantClient.cost(usage, provider: .anthropic) > 0)
        #expect(AIProvider(rawValue: "openai") == .openAI && AIProvider.openAI.editorName == "OpenAI")
    }
}

/// Answers https://openai.stub/… like the Chat Completions API, recording each request. With
/// `refuseEffort`, the first request with `reasoning_effort` gets the 400 a non-reasoning model gives.
nonisolated final class OpenAIStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [(auth: String?, body: [String: Any])] = []
    nonisolated(unsafe) static var refuseEffort = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "openai.stub" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.requests.append((request.value(forHTTPHeaderField: "Authorization"), body))
        let refuse = Self.refuseEffort && body["reasoning_effort"] != nil
        if refuse { Self.refuseEffort = false }
        let answer: [String: Any] = refuse
            ? ["error": ["message": "Unsupported parameter: 'reasoning_effort' is not supported with this model."]]
            : ["choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": "Hello."]]],
               "usage": ["prompt_tokens": 10, "completion_tokens": 2]]
        let response = HTTPURLResponse(url: request.url!, statusCode: refuse ? 400 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
