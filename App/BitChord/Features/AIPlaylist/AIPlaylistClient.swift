import BitChordCore
import Foundation

/// Talks to the chosen AI over HTTPS with the listener's key: straight from the phone to the
/// provider, nothing in between.
struct AIPlaylistClient: Sendable {
    var session: URLSession = BitChordHTTP.session

    /// The AI's playlist for `user`, already read and cleaned.
    func draft(provider: AIProvider, key: String, model: String, system: String, user: String) async throws -> AIPlaylistDraft {
        let request = try AIProviderAPI.generateRequest(provider, key: key, model: model, system: system, user: user)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw AIProviderAPI.error(provider, status: status, body: data) }
        let text = try AIProviderAPI.answerText(provider, data)
        return try AIPlaylistPrompt.parseDraft(text)
    }

    /// The models the key can use, which also proves the key works. Costs nothing.
    func models(provider: AIProvider, key: String) async throws -> [String] {
        let (data, response) = try await session.data(for: AIProviderAPI.modelsRequest(provider, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw AIProviderAPI.error(provider, status: status, body: data) }
        return AIProviderAPI.modelIds(provider, data)
    }
}

/// Each provider's request and answer, kept apart from the network so they can be tested.
enum AIProviderAPI {
    /// The Claude API version this request shape is written for.
    static let anthropicVersion = "2026-10-21"
    /// Lets a request a Claude model declines be answered by Anthropic's chosen fallback model
    /// instead of failing.
    static let anthropicFallbackBeta = "server-side-fallback-2026-07-01"
    static let timeout: TimeInterval = 180

    // MARK: Asking for a playlist

    static func generateRequest(_ provider: AIProvider, key: String, model: String, system: String, user: String) throws -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = model.isEmpty ? provider.defaultModel : model
        switch provider {
        case .claude:
            var body: [String: Any] = [
                "model": chosen,
                "max_tokens": 16_000,
                "system": system,
                "messages": [["role": "user", "content": user]],
            ]
            var output: [String: Any] = ["format": ["type": "json_schema", "schema": AIPlaylistPrompt.jsonSchema] as [String: Any]]
            if claudeTakesEffort(chosen) { output["effort"] = "medium" }
            body["output_config"] = output
            let fallback = claudeHasFallback(chosen)
            if fallback { body["fallbacks"] = "default" }
            var request = post("https://api.anthropic.com/v1/messages", body: body)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
            if fallback { request.setValue(anthropicFallbackBeta, forHTTPHeaderField: "anthropic-beta") }
            return request
        case .openAI:
            let body: [String: Any] = [
                "model": chosen,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
                "response_format": [
                    "type": "json_schema",
                    "json_schema": ["name": "playlist", "strict": true, "schema": AIPlaylistPrompt.jsonSchema] as [String: Any],
                ] as [String: Any],
            ]
            var request = post("https://api.openai.com/v1/chat/completions", body: body)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            return request
        case .gemini:
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]] as [String: Any]],
                "generationConfig": [
                    "responseMimeType": "application/json",
                    "responseSchema": AIPlaylistPrompt.geminiSchema,
                ] as [String: Any],
            ]
            let name = geminiModelName(chosen)
            let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            var request = post("https://generativelanguage.googleapis.com/v1beta/models/\(path):generateContent", body: body)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            return request
        }
    }

    /// Effort is how hard a Claude model thinks; the Claude 3 and Haiku 4 models don't take it.
    static func claudeTakesEffort(_ model: String) -> Bool {
        !(model.hasPrefix("claude-3") || model.hasPrefix("claude-haiku-4"))
    }

    /// The models whose declined requests Anthropic can hand to a fallback model.
    static func claudeHasFallback(_ model: String) -> Bool {
        model.hasPrefix("claude-opus-5") || model.hasPrefix("claude-sonnet-5-5") || model.hasPrefix("claude-fable-5")
    }

    /// A Gemini model as its path wants it: `models/` is added by the URL, so a pasted
    /// `models/gemini-…` loses it.
    static func geminiModelName(_ model: String) -> String {
        model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
    }

    private static func post(_ url: String, body: [String: Any]) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: Reading the answer

    /// The text of a successful answer, or why there isn't a usable one.
    static func answerText(_ provider: AIProvider, _ data: Data) throws -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AIPlaylistError.badAnswer
        }
        switch provider {
        case .claude:
            let stop = root["stop_reason"] as? String
            if stop == "refusal" { throw AIPlaylistError.refused }
            if stop == "max_tokens" { throw AIPlaylistError.truncated }
            // Thinking and fallback blocks come alongside; only the text blocks are the answer.
            let blocks = root["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw AIPlaylistError.badAnswer }
            return text
        case .openAI:
            guard let choice = (root["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any] else { throw AIPlaylistError.badAnswer }
            if let refusal = message["refusal"] as? String, !refusal.isEmpty { throw AIPlaylistError.refused }
            if (choice["finish_reason"] as? String) == "length" { throw AIPlaylistError.truncated }
            if (choice["finish_reason"] as? String) == "content_filter" { throw AIPlaylistError.refused }
            guard let text = message["content"] as? String, !text.isEmpty else { throw AIPlaylistError.badAnswer }
            return text
        case .gemini:
            if let feedback = root["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil {
                throw AIPlaylistError.refused
            }
            guard let candidate = (root["candidates"] as? [[String: Any]])?.first else { throw AIPlaylistError.badAnswer }
            switch candidate["finishReason"] as? String {
            case "MAX_TOKENS"?: throw AIPlaylistError.truncated
            case "SAFETY"?, "PROHIBITED_CONTENT"?, "BLOCKLIST"?, "SPII"?: throw AIPlaylistError.refused
            default: break
            }
            // Parts marked `thought` are the model's reasoning, not its answer.
            let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw AIPlaylistError.badAnswer }
            return text
        }
    }

    /// A failed request as something the listener can act on: a bad key, a limit, a busy service.
    static func error(_ provider: AIProvider, status: Int, body: Data) -> AIPlaylistError {
        let detail = errorMessage(body) ?? HTTPURLResponse.localizedString(forStatusCode: status)
        switch status {
        case 401, 403: return .invalidKey(provider, detail)
        // Gemini answers a bad key with 400 API_KEY_INVALID.
        case 400 where provider == .gemini && detail.localizedCaseInsensitiveContains("api key"):
            return .invalidKey(provider, detail)
        case 429: return .rateLimited(detail)
        case 500...599: return .unavailable(detail)
        default: return .http(status, detail)
        }
    }

    /// The message in an error body; all three providers put it at `error.message`.
    static func errorMessage(_ body: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let error = root["error"] as? [String: Any],
              let message = error["message"] as? String, !message.isEmpty else { return nil }
        return message
    }

    // MARK: Listing models

    static func modelsRequest(_ provider: AIProvider, key: String) -> URLRequest {
        var request: URLRequest
        switch provider {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=100")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .gemini:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// The chat models in a model list, newest-looking first for OpenAI and as listed otherwise.
    static func modelIds(_ provider: AIProvider, _ data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        switch provider {
        case .claude:
            return (root["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        case .openAI:
            let skipped = ["audio", "realtime", "tts", "transcribe", "image", "embedding", "search", "moderation", "instruct"]
            let ids = (root["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                .filter { id in id.hasPrefix("gpt-") && !skipped.contains { id.contains($0) } }
            return ids.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        case .gemini:
            return (root["models"] as? [[String: Any]] ?? []).compactMap { model -> String? in
                guard let name = model["name"] as? String, name.contains("gemini"),
                      (model["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") else { return nil }
                return geminiModelName(name)
            }
        }
    }
}
