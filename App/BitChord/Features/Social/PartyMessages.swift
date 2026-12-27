import Foundation

/// What went wrong with a party, in the app's language. BitChordKit and the party server say it in
/// English only; a sentence not known here is shown as it came, which still beats saying nothing.
enum PartyMessages {
    static func text(_ message: String) -> String {
        let plain = message.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        switch plain {
        case "Couldn't reach the party server", "No response from the party server": return L10n.partyServerSilent
        case "Sign in to listen together": return L10n.partySignInFirst
        case "A party code is six letters or digits": return L10n.partyBadCode
        case "Couldn't let you in — you've recently been kicked out of this party": return L10n.partyKicked
        case "That party is full": return L10n.listenTogetherFull
        case "No party with that code": return L10n.partyNotFound
        default: break
        }
        // A server that is down answers for itself: 502, 503, a page that isn't the party's.
        if plain.hasPrefix("The party server said 5") { return L10n.partyServerSilent }
        if plain.hasPrefix("The party server said 404") { return L10n.partyNotFound }
        return message
    }
}
