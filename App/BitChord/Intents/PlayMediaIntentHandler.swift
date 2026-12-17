import BitChordCore
import Intents
import UIKit

/// "Hey Siri, play Daft Punk in BitChord": SiriKit's media intent, handled inside the app.
///
/// Siri resolves the words into `mediaSearch`; the app searches and plays the best match, or
/// resumes when nothing was named ("Hey Siri, play music in BitChord"). While driving this is
/// CarPlay's search too — CarPlay gives audio apps no on-screen search.
final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let query = Self.query(of: intent)
        // What Siri understood, field by field: a wrong song is then either Siri's reading or the search.
        let search = intent.mediaSearch
        TrackLog.d("Voice", "Siri asked: type \(search?.mediaType.rawValue ?? 0), name '\(search?.mediaName ?? "")', artist '\(search?.artistName ?? "")', album '\(search?.albumName ?? "")' → query '\(query ?? "")'", about: nil)
        let outcome = await Self.play(query)
        return INPlayMediaIntentResponse(code: Self.code(for: outcome), userActivity: nil)
    }

    @MainActor
    private static func play(_ query: String?) async -> SystemPlayOutcome {
        await SystemIntentBridge.handler?.play(request: query) ?? .unavailable
    }

    /// The words to search for: the media's name or album, narrowed by the artist, else the artist
    /// alone ("play some Daft Punk").
    ///
    /// Siri often files a title that is also an album's under the album ("Riproduci Thriller di
    /// Michael Jackson" comes as album Thriller, artist Michael Jackson). Searching the artist
    /// alone then played their top song (Billie Jean), so the album's name leads the same way a
    /// song's would.
    static func query(of intent: INPlayMediaIntent) -> String? {
        let search = intent.mediaSearch
        func clean(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let artist = clean(search?.artistName)
        guard var query = clean(search?.mediaName) ?? clean(search?.albumName) else { return artist }
        // "Play Get Lucky by Daft Punk": the artist narrows the search the way typing both would.
        if let artist, !query.localizedCaseInsensitiveContains(artist) {
            query += " \(artist)"
        }
        return query
    }

    static func code(for outcome: SystemPlayOutcome) -> INPlayMediaIntentResponseCode {
        switch outcome {
        case .playing, .resumed: return .success
        // The search results need the screen.
        case .showedSearch: return .continueInApp
        case .nothingToPlay: return .failureNoUnplayedContent
        case .unavailable: return .failure
        }
    }
}

extension AppDelegate {
    /// In-app Siri intent handling (no Intents extension): Siri's media requests land here.
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? PlayMediaIntentHandler() : nil
    }
}
