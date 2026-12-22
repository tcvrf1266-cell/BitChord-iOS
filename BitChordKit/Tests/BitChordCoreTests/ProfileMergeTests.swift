import XCTest
@testable import BitChordCore

/// The profile sync's rules, driven as whole devices sharing one copy: what one changes the others
/// have after their next sync, and nothing one device can't read or doesn't know is ever taken
/// from the rest.
final class ProfileMergeTests: XCTestCase {
    /// The copy every device reads and writes.
    private final class Cloud { var state: ProfileState? }

    private final class Device {
        var values: [String: String]
        var unreadable: Set<String> = []
        /// Keys this build can store; nil for all.
        var known: ((String) -> Bool)?
        private(set) var shadow = ProfileShadow()
        private(set) var uploads = 0

        init(_ values: [String: String] = [:]) { self.values = values }

        var snapshot: ProfileSnapshot {
            ProfileSnapshot(values: values.filter { pair in !unreadable.contains { pair.key.hasPrefix($0) } }, unreadable: unreadable)
        }

        func note(at now: Double) {
            shadow = ProfileMerge.noteChanges(snapshot, shadow: shadow, now: now, fingerprint: { "#" + $0 })
        }

        func sync(_ cloud: Cloud, at now: Double) {
            let plan = ProfileMerge.plan(snapshot, shadow: shadow, remote: cloud.state, now: now, fingerprint: { "#" + $0 })
            if plan.needsUpload { cloud.state = plan.state; uploads += 1 }
            for (key, value) in plan.apply where known?(key) ?? true { values[key] = value }
            shadow = ProfileMerge.agreed(on: plan.state, after: snapshot, fingerprint: { "#" + $0 })
        }
    }

    func testANewDeviceTakesTheWholeProfile() {
        let cloud = Cloud()
        let phone = Device(["set.theme": "dark", "cred.discord": "token", "blob.pins": "a,b"])
        phone.sync(cloud, at: 100)
        let tablet = Device()
        tablet.sync(cloud, at: 200)
        XCTAssertEqual(tablet.values, phone.values)
        XCTAssertEqual(tablet.uploads, 0, "taking the profile changes nothing in it")
    }

    func testAFreshInstallNeverOverridesTheProfileButAddsWhatItLacked() {
        let cloud = Cloud()
        let phone = Device(["set.theme": "dark"])
        phone.sync(cloud, at: 100)
        let tablet = Device(["set.theme": "light", "cred.gemini": "key"])
        tablet.sync(cloud, at: 200)
        XCTAssertEqual(tablet.values, ["set.theme": "dark", "cred.gemini": "key"])
        phone.sync(cloud, at: 300)
        XCTAssertEqual(phone.values, tablet.values)
    }

    func testAChangeReachesTheOtherDeviceAndBack() {
        let cloud = Cloud()
        let phone = Device(["cred.key": "one"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        phone.values["cred.key"] = "two"
        phone.sync(cloud, at: 120); tablet.sync(cloud, at: 130)
        XCTAssertEqual(tablet.values["cred.key"], "two")
        tablet.values["cred.key"] = "three"
        tablet.sync(cloud, at: 140); phone.sync(cloud, at: 150)
        XCTAssertEqual(phone.values["cred.key"], "three")
    }

    func testDifferentChangesOnTwoDevicesAreBothKept() {
        let cloud = Cloud()
        let phone = Device(["a": "1", "b": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        phone.values["a"] = "2"; tablet.values["b"] = "2"
        phone.sync(cloud, at: 120); tablet.sync(cloud, at: 130); phone.sync(cloud, at: 140)
        XCTAssertEqual(phone.values, ["a": "2", "b": "2"])
        XCTAssertEqual(tablet.values, phone.values)
    }

    func testTheLaterOfTwoChangesToOneThingWinsEvenWhenItSyncsFirst() {
        let cloud = Cloud()
        let phone = Device(["a": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        phone.values["a"] = "early"; phone.note(at: 120)
        tablet.values["a"] = "late"; tablet.sync(cloud, at: 130)
        phone.sync(cloud, at: 140); tablet.sync(cloud, at: 150)
        XCTAssertEqual(phone.values["a"], "late")
        XCTAssertEqual(tablet.values["a"], "late")
    }

    func testARemovalTravelsAndDoesNotComeBack() {
        let cloud = Cloud()
        let phone = Device(["cred.discord": "token", "set.x": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        phone.values["cred.discord"] = nil
        phone.sync(cloud, at: 120); tablet.sync(cloud, at: 130); phone.sync(cloud, at: 140)
        XCTAssertNil(tablet.values["cred.discord"])
        XCTAssertNil(phone.values["cred.discord"])
        tablet.values["cred.discord"] = "again"
        tablet.sync(cloud, at: 150); phone.sync(cloud, at: 160)
        XCTAssertEqual(phone.values["cred.discord"], "again")
    }

    func testAKeychainThatCannotBeReadRemovesNothingAnywhere() {
        let cloud = Cloud()
        let phone = Device(["cred.discord": "token", "set.x": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        phone.unreadable = ["cred."]
        phone.values["set.x"] = "2"
        phone.sync(cloud, at: 120); tablet.sync(cloud, at: 130)
        XCTAssertEqual(tablet.values, ["cred.discord": "token", "set.x": "2"])
        // Readable again and unchanged: still nothing to say.
        phone.unreadable = []
        phone.sync(cloud, at: 140); tablet.sync(cloud, at: 150)
        XCTAssertEqual(tablet.values["cred.discord"], "token")
        XCTAssertEqual(phone.values["cred.discord"], "token")
    }

    func testASettingOfANewerBuildSurvivesAnOlderOne() {
        let cloud = Cloud()
        let new = Device(["set.future": "on"]), old = Device()
        old.known = { $0 != "set.future" }
        new.sync(cloud, at: 100)
        for now in [110.0, 120, 130] { old.sync(cloud, at: now) }
        new.sync(cloud, at: 140)
        XCTAssertEqual(new.values["set.future"], "on")
        XCTAssertEqual(cloud.state?.entries["set.future"]?.v, "on")
    }

    func testAClockThatRunsBehindStillChangesThings() {
        let cloud = Cloud()
        let phone = Device(["a": "1"]), tablet = Device()
        phone.sync(cloud, at: 1_000); tablet.sync(cloud, at: 10)
        tablet.values["a"] = "2"
        tablet.sync(cloud, at: 20); phone.sync(cloud, at: 1_010)
        XCTAssertEqual(phone.values["a"], "2")
    }

    /// Drive has no "only if unchanged" write: two devices syncing at the same moment can leave
    /// one's copy over the other's. The one written over puts its change back at its next sync.
    func testACopyWrittenOverIsPutBack() {
        let cloud = Cloud()
        let phone = Device(["a": "1", "b": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        let before = cloud.state
        phone.values["a"] = "2"; phone.sync(cloud, at: 120)
        cloud.state = before
        tablet.values["b"] = "2"; tablet.sync(cloud, at: 121)
        phone.sync(cloud, at: 130); tablet.sync(cloud, at: 140)
        XCTAssertEqual(cloud.state?.entries["a"]?.v, "2")
        XCTAssertEqual(tablet.values, ["a": "2", "b": "2"])
        XCTAssertEqual(phone.values, tablet.values)
    }

    func testNothingChangedSendsNothing() {
        let cloud = Cloud()
        let phone = Device(["a": "1"]), tablet = Device()
        phone.sync(cloud, at: 100); tablet.sync(cloud, at: 110)
        for now in [120.0, 130, 140] { phone.sync(cloud, at: now); tablet.sync(cloud, at: now + 1) }
        XCTAssertEqual(phone.uploads, 1)
        XCTAssertEqual(tablet.uploads, 0)
    }

    func testMergingIsTheSameFromEitherSide() {
        let a = ProfileState(entries: ["x": .init(t: 1, v: "a"), "y": .init(t: 5, v: nil), "z": .init(t: 2, v: "z")])
        let b = ProfileState(entries: ["x": .init(t: 1, v: "b"), "y": .init(t: 5, v: "kept")])
        XCTAssertEqual(a.merged(with: b), b.merged(with: a))
        XCTAssertEqual(a.merged(with: b).entries["y"]?.v, "kept")
    }
}
