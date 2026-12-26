import XCTest
@testable import BitChordCore

/// The name the diagnostic log is shared under.
final class InstallProfileTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_798_041_495)
    private let zone = TimeZone(identifier: "Europe/Rome")!

    func testTheNameSaysWhoSignedTheApp() {
        let profile = InstallProfile(variant: .full, signer: .enterprise)
        XCTAssertEqual(profile.logFileName(at: date, timeZone: zone), "bitchord_full_Enterprise_2026-12-23_16-58.log")
    }

    /// Some signing services take the provisioning profile out of the app: nothing says who signed it.
    func testAnUnknownSignerIsLeftOut() {
        let profile = InstallProfile(variant: .full, signer: .unknown, profileDetails: "no provisioning profile in the bundle")
        XCTAssertEqual(profile.logFileName(at: date, timeZone: zone), "bitchord_full_2026-12-23_16-58.log")
        XCTAssertEqual(profile.logFileName(at: date, timeZone: zone, index: 1), "bitchord_full_2026-12-23_16-58_part2.log")
        XCTAssertEqual(profile.summary, "full IPA (no provisioning profile in the bundle)")
    }
}
