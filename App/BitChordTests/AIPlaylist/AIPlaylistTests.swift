import BitChordCore
import Replay
import XCTest
@testable import BitChord

/// AI playlists: what is asked of each provider, how each answer is read, and how the matched songs
/// are cut to the size the listener asked for.
@MainActor
final class AIPlaylistTests: XCTestCase {
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func song(_ id: String, _ duration: String?) -> Song {
        Song(videoId: id, title: "Song \(id)", artist: "Artist", durationText: duration)
    }

    // MARK: Requests

    func testGroqAndOpenRouterAreAskedThroughTheirOpenAIStyleAPIs() throws {
        let groq = try AIProviderAPI.generateRequest(.groq, key: "gsk", model: "", system: "s", user: "u", fast: true)
        XCTAssertEqual(groq.url?.absoluteString, "https://api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(groq.value(forHTTPHeaderField: "Authorization"), "Bearer gsk")
        let groqBody = try body(groq)
        XCTAssertEqual(groqBody["model"] as? String, "openai/gpt-oss-120b", "blank means the default model")
        XCTAssertEqual((groqBody["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        XCTAssertEqual(groqBody["reasoning_effort"] as? String, "low", "gpt-oss takes a reasoning effort")

        let llama = try AIProviderAPI.generateRequest(.groq, key: "gsk", model: "llama-3.3-70b-versatile", system: "s", user: "u", fast: true)
        XCTAssertNil(try body(llama)["reasoning_effort"], "Llama rejects the field")
        XCTAssertEqual(try body(llama)["max_tokens"] as? Int, 4_096, "small Groq models refuse more")
        XCTAssertTrue(AIPlaylistPrompt.system.lowercased().contains("json"),
                      "Groq refuses JSON mode unless the messages say json")

        let router = try AIProviderAPI.generateRequest(.openRouter, key: "sk-or", model: "x:free", system: "s", user: "u")
        XCTAssertEqual(router.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(router.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or")
    }

    func testGeminiRequests() throws {
        let gemini = try AIProviderAPI.generateRequest(.gemini, key: "AIza", model: "models/gemini-test", system: "s", user: "u")
        XCTAssertEqual(gemini.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent")
        XCTAssertEqual(gemini.value(forHTTPHeaderField: "x-goog-api-key"), "AIza")
        XCTAssertNil(gemini.url?.query, "the key never goes in the URL")
        let config = try XCTUnwrap(try body(gemini)["generationConfig"] as? [String: Any])
        XCTAssertEqual(config["responseMimeType"] as? String, "application/json")
    }

    func testThePromptCarriesTheSizeAndTheProfileOnlyWhenGiven() {
        let plain = AIPlaylistPrompt.user(prompt: " jazz, voices only ", size: .songs(20), taste: nil)
        XCTAssertTrue(plain.contains("Request: jazz, voices only"))
        XCTAssertTrue(plain.contains("Suggest 25 songs"))
        XCTAssertFalse(plain.contains("profile"))
        let big = AIPlaylistPrompt.user(prompt: "90s dance", size: .songs(200), taste: nil)
        XCTAssertTrue(big.contains("Suggest 60 songs"), "a long list is asked for a batch at a time")

        let taste = AITasteProfile(topArtists: ["Chet Baker"], topGenres: ["Jazz"], likedSongs: ["So What — Miles Davis"])
        let personal = AIPlaylistPrompt.user(prompt: "jazz", size: .minutes(60), taste: taste)
        XCTAssertTrue(personal.contains("about 60 minutes"))
        XCTAssertTrue(personal.contains("Most played artists: Chet Baker"))
        XCTAssertTrue(personal.contains("Liked songs: So What — Miles Davis"))
        XCTAssertFalse(personal.contains("Most played songs"), "empty lists are left out")
    }

    // MARK: Answers

    func testEachProvidersAnswerIsReadFromItsOwnShape() throws {
        let draft = #"{"title":"Voci","description":"Solo voci","tracks":[{"title":"Nature Boy","artist":"Nat King Cole"}]}"#
        let openAI = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": draft]] as [String: Any]],
        ])
        XCTAssertEqual(try AIProviderAPI.answerText(.groq, openAI), draft)
        XCTAssertEqual(try AIProviderAPI.answerText(.openRouter, openAI), draft)

        let gemini = try JSONSerialization.data(withJSONObject: [
            "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "thinking", "thought": true] as [String: Any], ["text": draft]]]] as [String: Any]],
        ])
        XCTAssertEqual(try AIProviderAPI.answerText(.gemini, gemini), draft)

        let parsed = try AIPlaylistPrompt.parseDraft(draft)
        XCTAssertEqual(parsed.title, "Voci")
        XCTAssertEqual(parsed.tracks, [AISuggestedTrack(title: "Nature Boy", artist: "Nat King Cole")])
    }

    func testRefusalsAndCutOffAnswersAreSaidPlainly() throws {
        let refused = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": "content_filter", "message": ["content": ""]] as [String: Any]],
        ])
        XCTAssertThrowsError(try AIProviderAPI.answerText(.groq, refused)) { XCTAssertEqual($0 as? AIPlaylistError, .refused) }
        let cut = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": "length", "message": ["content": "{"]] as [String: Any]],
        ])
        XCTAssertThrowsError(try AIProviderAPI.answerText(.openRouter, cut)) { XCTAssertEqual($0 as? AIPlaylistError, .truncated) }
        let blocked = try JSONSerialization.data(withJSONObject: ["promptFeedback": ["blockReason": "SAFETY"]])
        XCTAssertThrowsError(try AIProviderAPI.answerText(.gemini, blocked)) { XCTAssertEqual($0 as? AIPlaylistError, .refused) }
    }

    func testADraftIsReadThroughFencesAndCleanedOfRepeats() throws {
        let text = """
        ```json
        {"title":" Mix ","tracks":[{"title":"A","artist":"X"},{"title":"a ","artist":"x"},{"title":" ","artist":"Y"},{"title":"B","artist":"Y"}]}
        ```
        """
        let draft = try AIPlaylistPrompt.parseDraft(text)
        XCTAssertEqual(draft.title, "Mix")
        XCTAssertEqual(draft.description, "", "a missing description is not an error")
        XCTAssertEqual(draft.tracks.map(\.title), ["A", "B"])
        XCTAssertThrowsError(try AIPlaylistPrompt.parseDraft("Sorry, I can't.")) { XCTAssertEqual($0 as? AIPlaylistError, .badAnswer) }
    }

    func testErrorsBecomeSomethingToActOn() {
        let body = Data(#"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        XCTAssertEqual(AIProviderAPI.error(.groq, status: 401, body: body), .invalidKey(.groq, "invalid x-api-key"))
        XCTAssertEqual(AIProviderAPI.error(.openRouter, status: 429, body: Data(#"{"error":{"message":"quota"}}"#.utf8)), .rateLimited("quota"))
        XCTAssertEqual(AIProviderAPI.error(.groq, status: 529, body: Data(#"{"error":{"message":"Overloaded"}}"#.utf8)), .unavailable("Overloaded"))
        let gemini = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        XCTAssertEqual(AIProviderAPI.error(.gemini, status: 400, body: gemini),
                       .invalidKey(.gemini, "API key not valid. Please pass a valid API key."))
    }

    func testModelListsKeepTheChatModels() throws {
        let router = Data(#"{"data":[{"id":"deepseek/deepseek-chat-v3.1:free"},{"id":"openai/gpt-5"},{"id":"meta-llama/llama-3.3-70b-instruct:free"}]}"#.utf8)
        XCTAssertEqual(Set(AIProviderAPI.modelIds(.openRouter, router)),
                       ["deepseek/deepseek-chat-v3.1:free", "meta-llama/llama-3.3-70b-instruct:free"], "only the free models")
        let gemini = Data(#"{"models":[{"name":"models/gemini-flash-latest","supportedGenerationMethods":["generateContent"]},{"name":"models/embedding-001","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
        XCTAssertEqual(AIProviderAPI.modelIds(.gemini, gemini), ["gemini-flash-latest"])
        let groq = Data(#"{"data":[{"id":"openai/gpt-oss-120b"},{"id":"whisper-large-v3"}]}"#.utf8)
        XCTAssertEqual(AIProviderAPI.modelIds(.groq, groq), ["openai/gpt-oss-120b", "whisper-large-v3"])
        XCTAssertEqual(AIModelLadder.rank(.groq, AIProviderAPI.modelIds(.groq, groq)), ["openai/gpt-oss-120b"], "Whisper isn't a chat model")
        XCTAssertFalse(AIModelLadder.rank(.gemini, ["gemini-pro-latest", "gemini-flash-latest"]).contains("gemini-pro-latest"),
                       "Pro has no free quota, so Automatic leaves it out")
    }

    // MARK: Size

    func testTheSizeAsksForSpareSongsAndCutsTheMatches() {
        XCTAssertEqual(AIPlaylistSize.songs(20).songsToAsk, 25)
        XCTAssertEqual(AIPlaylistSize.songs(5).songsToAsk, 8)
        XCTAssertEqual(AIPlaylistSize.minutes(35).songsWanted, 10)

        let songs = (1...6).map { song("v\($0)", "3:00") }
        XCTAssertEqual(AIPlaylistSize.songs(4).fit(songs).map(\.videoId), ["v1", "v2", "v3", "v4"])
        XCTAssertTrue(AIPlaylistSize.songs(4).isSatisfied(by: Array(songs.prefix(4))))
        XCTAssertFalse(AIPlaylistSize.songs(4).isSatisfied(by: Array(songs.prefix(3))))

        // 15 minutes: five 3-minute songs fill it; a 15-minute epic that would overshoot is skipped.
        let withEpic = [song("a", "3:00"), song("epic", "15:00")] + (1...6).map { song("b\($0)", "3:00") }
        XCTAssertEqual(AIPlaylistSize.minutes(15).fit(withEpic).map(\.videoId), ["a", "b1", "b2", "b3", "b4"])
        XCTAssertEqual(AIPlaylistSize.seconds(of: song("x", nil)), AIPlaylistSize.unknownSongSeconds)
    }

    func testRepeatsOfOneVideoAreDropped() {
        let songs = [song("a", nil), song("b", nil), song("a", nil)]
        XCTAssertEqual(AIPlaylistBuilder.unique(songs).map(\.videoId), ["a", "b"])
    }

    // MARK: Accounts

    func testKeysLiveInTheCredentialStoreAndTheFirstConnectedIsUsed() throws {
        let suite = "ai-playlist-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InMemoryCredentialStore()
        let accounts = AIPlaylistAccounts(credentials: store, defaults: defaults)
        XCTAssertNil(accounts.active)

        accounts.setKey("  gsk-123456  ", for: .groq)
        XCTAssertEqual(try store.string(forKey: AIProvider.groq.keychainKey), "gsk-123456")
        XCTAssertEqual(accounts.active, .groq, "the first AI connected makes the playlists")
        XCTAssertEqual(accounts.keyHint(for: .groq), "3456")
        XCTAssertNil(defaults.string(forKey: AIProvider.groq.keychainKey), "keys never go to the defaults")

        accounts.setKey("AIza", for: .gemini)
        XCTAssertEqual(accounts.active, .groq)
        accounts.select(.gemini)
        accounts.setModel("gemini-test", for: .gemini)
        let reopened = AIPlaylistAccounts(credentials: store, defaults: defaults)
        XCTAssertEqual(reopened.active, .gemini)
        XCTAssertEqual(reopened.model(for: .gemini), "gemini-test")
        XCTAssertEqual(reopened.model(for: .groq), "openai/gpt-oss-120b")

        reopened.setKey(nil, for: .gemini)
        XCTAssertEqual(reopened.active, .groq, "a disconnected pick falls back to one still connected")
    }

    func testTheTasteProfileKeepsNamesOnly() {
        let allTime = ReplaySummary(period: .allTime, label: "All time", totalMs: 0, totalPlays: 0,
                                    songs: [], artists: [ReplayRankedEntry(title: "Chet Baker", ms: 1, plays: 1)],
                                    albums: [], genres: [ReplayRankedEntry(title: "Jazz", ms: 1, plays: 1)])
        let month = ReplaySummary(period: .thisMonth, label: "Month", totalMs: 0, totalPlays: 0,
                                  songs: [], artists: [ReplayRankedEntry(title: "Chet Baker", ms: 1, plays: 1),
                                                       ReplayRankedEntry(title: "Bobby McFerrin", ms: 1, plays: 1)],
                                  albums: [], genres: [])
        let profile = AITasteReader.profile(allTime: allTime, month: month, liked: [song("l", nil)])
        XCTAssertEqual(profile.topArtists, ["Chet Baker"])
        XCTAssertEqual(profile.recentArtists, ["Bobby McFerrin"], "this month's artists not already in the top")
        XCTAssertEqual(profile.topGenres, ["Jazz"])
        XCTAssertEqual(profile.likedSongs, ["Song l — Artist"])
    }

    /// Groq's per-minute limit names its wait; the builder waits it out on the same model.
    func testARateLimitMessageGivesTheWaitItNames() {
        XCTAssertEqual(AIPlaylistBuilder.waitHint("Limit 8000, Used 4849, Requested 3610. Please try again in 3.457s. Need more tokens?"),
                       .milliseconds(3_457))
        XCTAssertEqual(AIPlaylistBuilder.waitHint("Please retry in 1m2.5s"), .milliseconds(62_500))
        XCTAssertNil(AIPlaylistBuilder.waitHint("The service is busy. Try again in a moment."))
    }
}
