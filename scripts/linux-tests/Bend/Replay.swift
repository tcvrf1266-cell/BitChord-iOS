import XCTest
@testable import Replay

final class BentInputTests: XCTestCase {
    func testBackups() throws {
        try bend("replay", bendable(".json"), as: .json) { data, _ in _ = try? ReplayBackup.decode(data) }
    }
}
