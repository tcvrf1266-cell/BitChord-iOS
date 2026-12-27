import ListenTogether
import XCTest
@testable import BitChord

/// What a party's failure says, which BitChordKit and the server only say in English.
final class PartyMessagesTests: XCTestCase {
    private var savedOverride: String?

    override func setUp() {
        super.setUp()
        savedOverride = LanguageBundle.override
        LanguageBundle.override = "it"
    }

    override func tearDown() {
        LanguageBundle.override = savedOverride
        super.tearDown()
    }

    /// The built-in server was suspended by its owner in December 2026 and answered 503 to everything.
    func testAServerThatIsDownSaysSoInItalian() {
        let down = "Il server dei party non risponde. Riprova più tardi."
        XCTAssertEqual(PartyMessages.text("The party server said 503."), down)
        XCTAssertEqual(PartyMessages.text(PartyClientError(code: "__transport__", message: "timed out").displayMessage), down)
    }

    func testTheKnownRefusalsAreTranslated() {
        XCTAssertEqual(PartyMessages.text("That party is full."), L10n.listenTogetherFull)
        XCTAssertEqual(PartyMessages.text("No party with that code"), L10n.partyNotFound)
        XCTAssertEqual(PartyMessages.text("A party code is six letters or digits."), "Il codice di un party ha sei lettere o cifre.")
        XCTAssertEqual(PartyMessages.text("Couldn’t let you in — you’ve recently been kicked out of this party."), L10n.partyKicked)
    }

    func testASentenceNotKnownIsShownAsItCame() {
        XCTAssertEqual(PartyMessages.text("This account can't be used to jam."), "This account can't be used to jam.")
    }
}
