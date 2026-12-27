import BitChordCore
import SwiftUI
import XCTest
@testable import BitChord

/// "Don't recommend this artist", as the app keeps it and lists it.
@MainActor
final class MutedArtistsStoreTests: XCTestCase {
    func testTheChoiceOutlivesTheAppAndCanBeUndone() throws {
        let name = "muted-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        MutedArtistsStore(defaults: defaults).mute(.init(name: "Drake", artistId: "UCdrake"))

        let again = MutedArtistsStore(defaults: defaults)
        XCTAssertTrue(again.artists.contains(name: "drake"))
        again.unmute(name: "Drake", artistId: "UCdrake")
        XCTAssertTrue(MutedArtistsStore(defaults: defaults).artists.isEmpty)
    }

    /// It follows the listener to their other devices.
    func testTheChoiceTravelsWithTheProfile() {
        XCTAssertTrue(ProfileValues.defaultNames.contains("muted_artists_v1"))
    }
}
