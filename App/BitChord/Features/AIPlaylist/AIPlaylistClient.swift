import BitChordCore
import Foundation

/// Talks to the chosen AI over HTTPS with the listener's key: straight from the phone to the
/// provider, nothing in between.
struct AIPlaylistClient: Sendable {
    var session: URLSession = BitChordHTTP.session

    /// The longest silence a streamed answer may keep before the request fails: a model thinking
    /// hard still sends keep-alive events, a dead connection sends nothing. Gemini sends nothing
    /// at all until its thinking is done, so this is also how long it may think. One overloaded
    /// model once held a request for the whole two minutes, while the next model answered in 30 s.
    static let stallTimeout: TimeInterval = 120
    /// The same with quick thinking asked for, when something has gone wrong well before this.
    static let fastStallTimeout: TimeInterval = 60
    /// The whole answer's ceiling, however steadily it trickles.
    static let answerTimeout: Duration = .seconds(600)

    /// The AI's playlist for `user`, already read and cleaned.
    ///
    /// Streamed: `onProgress` hears how many songs the answer has named so far as it is written,
    /// which is what the sheet shows, and an answer that takes minutes (a hundred songs from a
    /// model that thinks first took almost four) is never cut off by an idle timeout while it is
    /// still arriving. An answer that breaks off part way keeps the songs it had named
    /// (``AIPlaylistPrompt/salvage(_:)``) when there are enough of them to be worth having.
    ///
    /// `onTrack` hears each song as soon as it is written whole, so it can be looked up on YouTube
    /// Music while the rest is still being written; once `stopEarly` says enough have been found,
    /// the rest of the answer isn't waited for. `fast` asks the model to think only briefly
    /// (``AIProviderAPI/generateRequest(_:key:model:system:user:stream:fast:)``).
    func draft(provider: AIProvider, key: String, model: String, system: String, user: String,
               wanted: Int = 1, fast: Bool = false,
               onProgress: @escaping @Sendable (Int) async -> Void = { _ in },
               onTrack: @escaping @Sendable (AISuggestedTrack) async -> Void = { _ in },
               stopEarly: @escaping @Sendable () async -> Bool = { false }) async throws -> AIPlaylistDraft {
        var request = try AIProviderAPI.generateRequest(provider, key: key, model: model, system: system, user: user,
                                                        stream: true, fast: fast)
        let stall = fast ? Self.fastStallTimeout : Self.stallTimeout
        request.timeoutInterval = stall
        let started = ContinuousClock.now
        let name = provider.shortName
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        TrackLog.i("AIPlaylist", "asking \(name) (\(trimmedModel.isEmpty ? provider.defaultModel : trimmedModel)) for \(wanted) songs"
                   + (fast ? ", quick thinking" : ""), about: nil)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let failure = AIPlaylistError.from(error, stall: stall)
            TrackLog.w("AIPlaylist", "\(name) didn't answer after \(TrackLog.ms(since: started))ms: \(failure.localizedDescription)", about: nil)
            throw failure
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 64 * 1_024 { break }
            }
            let error = AIProviderAPI.error(provider, status: status, body: body)
            TrackLog.w("AIPlaylist", "\(name) answered HTTP \(status): \(error.localizedDescription)", about: nil)
            throw error
        }
        TrackLog.i("AIPlaylist", "\(name) started answering after \(TrackLog.ms(since: started))ms", about: nil)
        var reader = AIStreamReader(provider: provider)
        do {
            var reported = 0
            for try await line in bytes.lines {
                try reader.consume(line)
                if reader.songsNamed != reported {
                    reported = reader.songsNamed
                    await onProgress(reported)
                    // Read once per song named: by then the song before it is written whole.
                    for track in reader.takeNewTracks() { await onTrack(track) }
                    if await stopEarly(), let enough = AIPlaylistPrompt.salvage(reader.text) {
                        TrackLog.i("AIPlaylist", "\(name) had named enough songs after \(reader.songsNamed) "
                                   + "in \(TrackLog.ms(since: started))ms; the rest isn't waited for", about: nil)
                        bytes.task.cancel()
                        return enough
                    }
                }
                if reader.isDone { break }
                if started.duration(to: .now) > Self.answerTimeout { throw URLError(.timedOut) }
            }
            let text = try reader.answer()
            for track in reader.takeNewTracks() { await onTrack(track) }
            TrackLog.i("AIPlaylist", "\(name) answered \(reader.songsNamed) songs (\(text.utf8.count) bytes) in \(TrackLog.ms(since: started))ms", about: nil)
            return try AIPlaylistPrompt.parseDraft(text)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            // Broken off (the connection, the token ceiling, a stall): what was written so far.
            let salvaged = AIPlaylistPrompt.salvage(reader.text)
            let enough = max(5, wanted / 3)
            TrackLog.w("AIPlaylist", "\(name) answer broke off after \(reader.songsNamed) songs in \(TrackLog.ms(since: started))ms "
                       + "(\(error.localizedDescription)); \(salvaged?.tracks.count ?? 0) usable", about: nil)
            if let salvaged, salvaged.tracks.count >= enough, (error as? AIPlaylistError) != .refused {
                for track in reader.takeNewTracks() { await onTrack(track) }
                return salvaged
            }
            throw AIPlaylistError.from(error, stall: stall)
        }
    }

    /// The models the key can use, which also proves the key works. Costs nothing.
    func models(provider: AIProvider, key: String) async throws -> [String] {
        let (data, response) = try await session.data(for: AIProviderAPI.modelsRequest(provider, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw AIProviderAPI.error(provider, status: status, body: data) }
        return AIProviderAPI.modelIds(provider, data)
    }
}

/// Reads a provider's server-sent events into the answer's text, counting the songs it names as
/// they arrive. Claude: `content_block_delta` text deltas, the stop reason on `message_delta`.
/// OpenAI: `choices[0].delta.content`, then `[DONE]`. Gemini (`alt=sse`): each event a partial
/// `generateContent` answer whose non-thought parts carry the text.
struct AIStreamReader {
    let provider: AIProvider
    private(set) var text = ""
    /// The songs named so far: each track object carries one `"artist"` key, the playlist none.
    private(set) var songsNamed = 0
    private(set) var isDone = false
    private var stopReason: String?
    private var refused = false
    private var bytes: [UInt8] = []
    private var scanned = 0
    private static let marker = Array("\"artist\"".utf8)
    /// Where ``takeNewTracks()`` read up to, in UTF-8 bytes of `text`.
    private var tracksRead = 0
    private let trackPattern = AIPlaylistPrompt.trackPattern()

    init(provider: AIProvider) {
        self.provider = provider
    }

    /// The track objects written whole since the last call, in order.
    mutating func takeNewTracks() -> [AISuggestedTrack] {
        guard let trackPattern, tracksRead < text.utf8.count else { return [] }
        let start = text.utf8.index(text.startIndex, offsetBy: tracksRead)
        let found = AIPlaylistPrompt.tracks(in: text[start...], pattern: trackPattern)
        if let end = found.end { tracksRead = text.utf8.distance(from: text.startIndex, to: end) }
        return found.tracks
    }

    mutating func consume(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            isDone = true
            return
        }
        guard let root = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
        if let error = root["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? (error["type"] as? String) ?? "error"
            switch (error["type"] as? String) ?? (error["status"] as? String) ?? "" {
            case "rate_limit_error", "RESOURCE_EXHAUSTED", "rate_limit_exceeded": throw AIPlaylistError.rateLimited(message)
            case "authentication_error", "permission_error", "UNAUTHENTICATED", "PERMISSION_DENIED":
                throw AIPlaylistError.invalidKey(provider, message)
            default: throw AIPlaylistError.unavailable(message)
            }
        }
        switch provider {
        case .claude:
            switch root["type"] as? String {
            case "content_block_delta":
                if let delta = root["delta"] as? [String: Any], (delta["type"] as? String) == "text_delta",
                   let piece = delta["text"] as? String {
                    append(piece)
                }
            case "message_delta":
                if let reason = (root["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            case "message_stop":
                isDone = true
            default:
                break
            }
        case .openAI:
            guard let choice = (root["choices"] as? [[String: Any]])?.first else { return }
            if let delta = choice["delta"] as? [String: Any] {
                if let piece = delta["content"] as? String { append(piece) }
                if let refusal = delta["refusal"] as? String, !refusal.isEmpty { refused = true }
            }
            if let reason = choice["finish_reason"] as? String { stopReason = reason }
        case .gemini:
            if let feedback = root["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil { refused = true }
            guard let candidate = (root["candidates"] as? [[String: Any]])?.first else { return }
            let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts where (part["thought"] as? Bool) != true {
                if let piece = part["text"] as? String { append(piece) }
            }
            if let reason = candidate["finishReason"] as? String { stopReason = reason }
        }
    }

    /// The finished answer's text, or why there isn't a usable one.
    func answer() throws -> String {
        if refused { throw AIPlaylistError.refused }
        switch (provider, stopReason) {
        case (.claude, "refusal"?), (.openAI, "content_filter"?),
             (.gemini, "SAFETY"?), (.gemini, "PROHIBITED_CONTENT"?), (.gemini, "BLOCKLIST"?), (.gemini, "SPII"?):
            throw AIPlaylistError.refused
        case (.claude, "max_tokens"?), (.openAI, "length"?), (.gemini, "MAX_TOKENS"?):
            throw AIPlaylistError.truncated
        default:
            break
        }
        guard !text.isEmpty else { throw AIPlaylistError.badAnswer }
        return text
    }

    private mutating func append(_ piece: String) {
        text += piece
        bytes.append(contentsOf: piece.utf8)
        // Every start position is tested once, when the whole marker fits after it, so a marker
        // split across two pieces is still counted, and never twice.
        let marker = Self.marker
        var index = scanned
        while index + marker.count <= bytes.count {
            if bytes[index] == marker[0], bytes[index..<(index + marker.count)].elementsEqual(marker) {
                songsNamed += 1
                index += marker.count
            } else {
                index += 1
            }
        }
        scanned = index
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

    /// `fast` asks a thinking model to think only briefly (Claude's effort `low`, OpenAI's
    /// `reasoning_effort` `low`, Gemini's thinking level or budget): picking songs needs little
    /// reasoning, and a Gemini model thinking at length was logged taking 28 s before its first
    /// word. A model that rejects the setting is asked again without it (``AIPlaylistBuilder``).
    static func generateRequest(_ provider: AIProvider, key: String, model: String, system: String, user: String,
                                stream: Bool = false, fast: Bool = false) throws -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = model.isEmpty ? provider.defaultModel : model
        switch provider {
        case .claude:
            var body: [String: Any] = [
                "model": chosen,
                // Room for the thinking a long list takes as well as the list itself; streamed,
                // so a long answer is no request timeout.
                "max_tokens": stream ? 32_000 : 16_000,
                "system": system,
                "messages": [["role": "user", "content": user]],
            ]
            if stream { body["stream"] = true }
            var output: [String: Any] = ["format": ["type": "json_schema", "schema": AIPlaylistPrompt.jsonSchema] as [String: Any]]
            if claudeTakesEffort(chosen) { output["effort"] = fast ? "low" : "medium" }
            body["output_config"] = output
            let fallback = claudeHasFallback(chosen)
            if fallback { body["fallbacks"] = "default" }
            var request = post("https://api.anthropic.com/v1/messages", body: body)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
            if fallback { request.setValue(anthropicFallbackBeta, forHTTPHeaderField: "anthropic-beta") }
            return request
        case .openAI:
            var body: [String: Any] = [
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
            if stream { body["stream"] = true }
            if fast, openAIReasons(chosen) { body["reasoning_effort"] = "low" }
            var request = post("https://api.openai.com/v1/chat/completions", body: body)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            return request
        case .gemini:
            var generation: [String: Any] = [
                "responseMimeType": "application/json",
                "responseSchema": AIPlaylistPrompt.geminiSchema,
            ]
            if fast, let thinking = geminiQuickThinking(chosen) { generation["thinkingConfig"] = thinking }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]] as [String: Any]],
                "generationConfig": generation,
            ]
            let name = geminiModelName(chosen)
            let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            let method = stream ? "streamGenerateContent?alt=sse" : "generateContent"
            var request = post("https://generativelanguage.googleapis.com/v1beta/models/\(path):\(method)", body: body)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            return request
        }
    }

    /// Effort is how hard a Claude model thinks; the Claude 3 and Haiku 4 models don't take it.
    static func claudeTakesEffort(_ model: String) -> Bool {
        !(model.hasPrefix("claude-3") || model.hasPrefix("claude-haiku-4"))
    }

    /// Whether an OpenAI model reasons before answering and so takes `reasoning_effort`: the
    /// GPT-5 family and later, and the o-series.
    static func openAIReasons(_ model: String) -> Bool {
        let lower = model.lowercased()
        if lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") { return true }
        return lower.hasPrefix("gpt-") && AIModelLadder.version(lower, after: "gpt-") >= 5 && !lower.contains("chat")
    }

    /// The thinking setting that keeps a Gemini model's thinking short: a level from Gemini 3 on
    /// (and for the `-latest` aliases, which point there), a budget on 2.5 (512 is within every
    /// 2.5 model's range), nothing for older models, which don't think.
    static func geminiQuickThinking(_ model: String) -> [String: Any]? {
        let lower = geminiModelName(model).lowercased()
        if lower.hasSuffix("-latest") { return ["thinkingLevel": "low"] }
        let version = AIModelLadder.version(lower, after: "gemini-")
        if version >= 3 { return ["thinkingLevel": "low"] }
        if version >= 2.5 { return ["thinkingBudget": 512] }
        return nil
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
        case 401, 403:
            // A 403 can also be a model this key may not use, which another model gets past.
            if status == 403, detail.localizedCaseInsensitiveContains("model") { return .http(status, detail) }
            return .invalidKey(provider, detail)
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
