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

    func testClaudeIsAskedForTheSchemaWithItsVersionKeyAndFallback() throws {
        let request = try AIProviderAPI.generateRequest(.claude, key: "sk-test", model: "", system: "sys", user: "jazz")
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let json = try body(request)
        XCTAssertEqual(json["model"] as? String, "claude-opus-5-5", "blank means the default model")
        XCTAssertEqual(json["fallbacks"] as? String, "default")
        XCTAssertEqual(json["system"] as? String, "sys")
        XCTAssertNil(json["temperature"])
        let output = try XCTUnwrap(json["output_config"] as? [String: Any])
        XCTAssertEqual(output["effort"] as? String, "medium")
        let format = try XCTUnwrap(output["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNotNil(format["schema"] as? [String: Any])

        let haiku = try AIProviderAPI.generateRequest(.claude, key: "k", model: "claude-haiku-5-5", system: "s", user: "u")
        XCTAssertNil(haiku.value(forHTTPHeaderField: "anthropic-beta"), "no server-side fallback for Haiku")
        XCTAssertNil(try body(haiku)["fallbacks"])
    }

    func testOpenAIAndGeminiRequests() throws {
        let openAI = try AIProviderAPI.generateRequest(.openAI, key: "sk-o", model: "gpt-x", system: "s", user: "u")
        XCTAssertEqual(openAI.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAI.value(forHTTPHeaderField: "Authorization"), "Bearer sk-o")
        let format = try XCTUnwrap(try body(openAI)["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertEqual((format["json_schema"] as? [String: Any])?["strict"] as? Bool, true)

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
        let claude = try JSONSerialization.data(withJSONObject: [
            "stop_reason": "end_turn",
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": draft]],
        ] as [String: Any])
        XCTAssertEqual(try AIProviderAPI.answerText(.claude, claude), draft)

        let openAI = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": draft]] as [String: Any]],
        ])
        XCTAssertEqual(try AIProviderAPI.answerText(.openAI, openAI), draft)

        let gemini = try JSONSerialization.data(withJSONObject: [
            "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "thinking", "thought": true] as [String: Any], ["text": draft]]]] as [String: Any]],
        ])
        XCTAssertEqual(try AIProviderAPI.answerText(.gemini, gemini), draft)

        let parsed = try AIPlaylistPrompt.parseDraft(draft)
        XCTAssertEqual(parsed.title, "Voci")
        XCTAssertEqual(parsed.tracks, [AISuggestedTrack(title: "Nature Boy", artist: "Nat King Cole")])
    }

    func testRefusalsAndCutOffAnswersAreSaidPlainly() throws {
        let refused = try JSONSerialization.data(withJSONObject: ["stop_reason": "refusal", "content": [] as [Any]] as [String: Any])
        XCTAssertThrowsError(try AIProviderAPI.answerText(.claude, refused)) { XCTAssertEqual($0 as? AIPlaylistError, .refused) }
        let cut = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": "length", "message": ["content": "{"]] as [String: Any]],
        ])
        XCTAssertThrowsError(try AIProviderAPI.answerText(.openAI, cut)) { XCTAssertEqual($0 as? AIPlaylistError, .truncated) }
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
        XCTAssertEqual(AIProviderAPI.error(.claude, status: 401, body: body), .invalidKey(.claude, "invalid x-api-key"))
        XCTAssertEqual(AIProviderAPI.error(.openAI, status: 429, body: Data(#"{"error":{"message":"quota"}}"#.utf8)), .rateLimited("quota"))
        XCTAssertEqual(AIProviderAPI.error(.claude, status: 529, body: Data(#"{"error":{"message":"Overloaded"}}"#.utf8)), .unavailable("Overloaded"))
        let gemini = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        XCTAssertEqual(AIProviderAPI.error(.gemini, status: 400, body: gemini),
                       .invalidKey(.gemini, "API key not valid. Please pass a valid API key."))
    }

    func testModelListsKeepTheChatModels() throws {
        let openAI = Data(#"{"data":[{"id":"gpt-5-mini"},{"id":"gpt-realtime"},{"id":"text-embedding-3"},{"id":"gpt-5.6-terra"}]}"#.utf8)
        XCTAssertEqual(Set(AIProviderAPI.modelIds(.openAI, openAI)), ["gpt-5.6-terra", "gpt-5-mini"])
        let gemini = Data(#"{"models":[{"name":"models/gemini-flash-latest","supportedGenerationMethods":["generateContent"]},{"name":"models/embedding-001","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
        XCTAssertEqual(AIProviderAPI.modelIds(.gemini, gemini), ["gemini-flash-latest"])
        let claude = Data(#"{"data":[{"id":"claude-opus-5-5","type":"model"}]}"#.utf8)
        XCTAssertEqual(AIProviderAPI.modelIds(.claude, claude), ["claude-opus-5-5"])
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

        accounts.setKey("  sk-ant-123456  ", for: .claude)
        XCTAssertEqual(try store.string(forKey: AIProvider.claude.keychainKey), "sk-ant-123456")
        XCTAssertEqual(accounts.active, .claude, "the first AI connected makes the playlists")
        XCTAssertEqual(accounts.keyHint(for: .claude), "3456")
        XCTAssertNil(defaults.string(forKey: AIProvider.claude.keychainKey), "keys never go to the defaults")

        accounts.setKey("AIza", for: .gemini)
        XCTAssertEqual(accounts.active, .claude)
        accounts.select(.gemini)
        accounts.setModel("gemini-test", for: .gemini)
        let reopened = AIPlaylistAccounts(credentials: store, defaults: defaults)
        XCTAssertEqual(reopened.active, .gemini)
        XCTAssertEqual(reopened.model(for: .gemini), "gemini-test")
        XCTAssertEqual(reopened.model(for: .claude), "claude-opus-5-5")

        reopened.setKey(nil, for: .gemini)
        XCTAssertEqual(reopened.active, .claude, "a disconnected pick falls back to one still connected")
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
}
