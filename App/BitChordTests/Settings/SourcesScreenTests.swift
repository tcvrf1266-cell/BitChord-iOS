import BitChordCore
import Sources
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING §2.8 "Add-on sources (lossless)", "JioSaavn source", "Legacy JS module sources", and the
/// SMB / WebDAV connection setup, as the Sources screen drives them.
@MainActor
final class SourcesScreenModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SettingsStubURLProtocol.reset()
    }

    private let manifest = #"{"id":"com.test.addon","name":"Test Addon","version":"2.1.0","resources":["search","stream"]}"#

    // MARK: Add-on sources

    func testAddingAnAddonTestsItThenSavesItUnderItsOwnName() async {
        SettingsStubURLProtocol.reply("addon.test/manifest.json", json: manifest)
        let registry = makeSettingsTestRegistry()
        let editor = AddonEditorModel(registry: registry, config: SourceConfig(kind: .addon))
        XCTAssertTrue(editor.isNew)
        XCTAssertEqual(editor.title, L10n.addAddon)
        XCTAssertFalse(editor.canSubmit)

        editor.url = "https://addon.test/manifest.json"
        let stored = await editor.run(save: false)
        XCTAssertFalse(stored)
        XCTAssertTrue(editor.statusIsGood)
        XCTAssertEqual(editor.status?.hasPrefix(L10n.connected), true)
        XCTAssertFalse(registry.configs.contains { $0.kind == .addon }, "Test must not store anything")

        // Editing the address clears a result that no longer describes it.
        editor.url = "https://addon.test"
        XCTAssertNil(editor.status)
        let saved = await editor.run(save: true)
        XCTAssertTrue(saved)
        XCTAssertEqual(registry.configs.first { $0.kind == .addon }?.label, "Test Addon")

        // The same addon again is refused, by name.
        let again = AddonEditorModel(registry: registry, config: SourceConfig(kind: .addon))
        again.url = "https://addon.test/"
        let savedAgain = await again.run(save: true)
        XCTAssertFalse(savedAgain)
        XCTAssertEqual(again.status, L10n.sourceAlreadyAdded("Test Addon"))
        XCTAssertEqual(registry.configs.filter { $0.kind == .addon }.count, 1)
    }

    func testAnAddressThatIsNothingIsNotSaved() async {
        let registry = makeSettingsTestRegistry()
        let editor = AddonEditorModel(registry: registry, config: SourceConfig(kind: .addon))
        editor.url = "https://nothing.test"
        let saved = await editor.run(save: true)
        XCTAssertFalse(saved)
        XCTAssertFalse(editor.statusIsGood)
        XCTAssertNotNil(editor.status)
        XCTAssertFalse(registry.configs.contains { $0.kind == .addon })
    }

    func testAddonsComeFirstInTheirDragOrderAndTheRestByRank() {
        let a = SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test")
        let b = SourceConfig(id: "b", kind: .addon, label: "B", baseUrl: "https://b.test")
        let c = SourceConfig(id: "c", kind: .addon, label: "C", baseUrl: "https://c.test")
        let model = SourcesModel(registry: makeSettingsTestRegistry([a, b, c]))
        XCTAssertEqual(model.fixed.map(\.kind), [.jioSaavn, .youtube])
        let before = model.addons.map(\.id)
        XCTAssertEqual(Set(before), ["a", "b", "c"])
        // Drag the last addon to the top.
        model.moveAddons(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(model.addons.map(\.id), [before[2], before[0], before[1]])
    }

    func testRowsSayWhatIsWrongOrWhatTheSourceIs() {
        let addon = SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test")
        XCTAssertEqual(SourcesModel.statusLine(addon, health: nil), L10n.checking)
        XCTAssertEqual(SourcesModel.statusLine(addon, health: .ok(detail: "v2")), "v2 · FLAC · Lossless · Hi-Res")
        XCTAssertEqual(SourcesModel.statusLine(addon, health: .unreachable("timed out")), L10n.sourceUnreachable("timed out"))
        XCTAssertEqual(SourcesModel.statusLine(addon, health: .rejected("no stream resource")), "no stream resource")
        XCTAssertEqual(SourcesModel.statusLine(SourceConfig(kind: .addon), health: nil), L10n.sourceSetupRequired)
        XCTAssertEqual(SourcesModel.statusLine(SourceConfig(kind: .youtube), health: nil), "Lossy · Full catalogue · Radio")
    }

    /// Under a Medium ceiling addons are skipped (High asks them for their compressed copy): the row says so and the footer says what caps it.
    func testTheCeilingInForceSkipsSourcesItDoesNotPermit() {
        let addon = SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test")
        let model = SourcesModel(registry: makeSettingsTestRegistry([addon]))
        XCTAssertTrue(SourcesModel.skippedByQuality(addon, ceiling: .medium))
        XCTAssertFalse(SourcesModel.skippedByQuality(addon, ceiling: .high))
        XCTAssertFalse(SourcesModel.skippedByQuality(addon, ceiling: .lossless))
        XCTAssertEqual(model.statusLine(addon, ceiling: .medium, metered: true), L10n.sourceSkippedByQuality(L10n.mobileData, L10n.medium))
        XCTAssertTrue(model.footer(ceiling: .medium).hasSuffix(L10n.sourcesQualityCapped))
        XCTAssertFalse(model.footer(ceiling: .high).contains(L10n.sourcesQualityCapped))
        XCTAssertFalse(model.footer(ceiling: .lossless).contains(L10n.sourcesNoLossless))
        XCTAssertTrue(SourcesModel(registry: makeSettingsTestRegistry()).footer(ceiling: .lossless).hasSuffix(L10n.sourcesNoLossless))
    }

    /// The manifest says all is well while every search is refused, which is what the row used to
    /// repeat (Edoardo's two Muzo accounts, 2026-12-26).
    func testAnAddonAtItsLimitSaysSoWhileItsManifestStillAnswers() async throws {
        SettingsStubURLProtocol.reply("addon.test/key/manifest.json", json: manifest)
        SettingsStubURLProtocol.reply("addon.test/key/usage", json: #"{"remainingToday":61.75,"dailyLimit":100}"#)
        SettingsStubURLProtocol.reply("addon.test/key/search", json: "{}", status: 429, headers: ["Retry-After": "3600"])
        let addon = SourceConfig(id: "a", kind: .addon, label: "Test Addon", baseUrl: "https://addon.test/key")
        let registry = makeSettingsTestRegistry([addon])
        let model = SourcesModel(registry: registry)
        XCTAssertEqual(model.addonState(addon)?.text, L10n.checking)

        await model.refreshHealth()
        await model.refreshAllowances()
        XCTAssertEqual(model.addonState(addon)?.kind, .working)
        XCTAssertEqual(model.addonState(addon)?.text, "\(L10n.addonStateActive) · \(L10n.addonStateLeft("61", "100"))")

        _ = try await registry.instance("a")?.search("a song", limit: 5, waitForAll: true, tier: .lossless)
        await model.refreshHealth()
        let state = try XCTUnwrap(model.addonState(addon))
        guard case .atLimit(let until?) = state.kind else { return XCTFail("\(state.kind)") }
        XCTAssertEqual(until.timeIntervalSinceNow, 3_600, accuracy: 60)
        XCTAssertEqual(state.text, "\(L10n.addonStateLimited) · \(L10n.addonStateRetry(AddonState.time(until)))")
        XCTAssertFalse(model.isRejected(addon), "a limit is not a wrong address")
        XCTAssertEqual(registry.addonsAtLimit()?.name, "Test Addon")
    }

    /// Edoardo switched an old addon off and couldn't find how to take it away (2027-01-01).
    func testAnAddonIsTakenAwayForGoodAndTheFooterSaysHow() {
        let old = SourceConfig(id: "old", kind: .addon, label: "Muzo Data", baseUrl: "https://old.test")
        let new = SourceConfig(id: "new", kind: .addon, label: "Muzo Data", baseUrl: "https://new.test")
        let registry = makeSettingsTestRegistry([old, new])
        let model = SourcesModel(registry: registry)
        XCTAssertTrue(model.footer(ceiling: .lossless).contains(L10n.sourcesEditHint))
        model.remove(old)
        XCTAssertEqual(model.addons.map(\.id), ["new"])
        XCTAssertNil(model.activity["old"])
        model.remove(new)
        XCTAssertFalse(model.footer(ceiling: .lossless).contains(L10n.sourcesEditHint))
        let fixed = model.fixed
        fixed.forEach(model.remove)
        XCTAssertEqual(model.fixed, fixed, "YouTube and JioSaavn stay")
    }

    func testTheStateLineTellsALimitFromAnOutageAndARefusal() {
        let spent = AddonActivity(atLimit: true, allowance: AddonAllowance(remainingToday: 0, dailyLimit: 100))
        XCTAssertEqual(AddonState(health: .ok(detail: nil), activity: spent).text,
                       "\(L10n.addonStateLimited) · \(L10n.addonStateLeft("0", "100"))")
        XCTAssertEqual(AddonState(health: .unreachable("timed out"), activity: AddonActivity()).text, L10n.addonStateDown)
        let back = Date().addingTimeInterval(300)
        XCTAssertEqual(AddonState(health: .ok(detail: nil), activity: AddonActivity(downUntil: back)).text,
                       "\(L10n.addonStateDown) · \(L10n.addonStateRetry(AddonState.time(back)))")
        let refusing = AddonActivity(allowance: AddonAllowance(remainingToday: 40, dailyLimit: 100), files: .allRefused)
        XCTAssertEqual(AddonState(health: .ok(detail: nil), activity: refusing).text,
                       "\(L10n.addonStateFilesRefused) · \(L10n.addonStateLeft("40", "100"))")
        let half = AddonActivity(allowance: AddonAllowance(remainingToday: 40, dailyLimit: 100), files: .someRefused)
        XCTAssertEqual(AddonState(health: .ok(detail: nil), activity: half).text,
                       "\(L10n.addonStateSomeFilesRefused) · \(L10n.addonStateLeft("40", "100"))")
        XCTAssertEqual(AddonState(health: .rejected("HTTP 401"), activity: spent).text, L10n.addonStateRefused)
        // Off, or not an add-on: the row has no state line.
        var off = SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test")
        off.enabled = false
        let model = SourcesModel(registry: makeSettingsTestRegistry([off]))
        XCTAssertNil(model.addonState(off))
        XCTAssertNil(model.addonState(SourceConfig(kind: .youtube)))
    }

    /// The rows as the listener sees them, in Italian: working, at its limit, refused. Kept as a
    /// picture with the results.
    func testTheStateLinesArePictured() async throws {
        let before = LanguageBundle.override
        LanguageBundle.override = "it"
        defer { LanguageBundle.override = before }
        for (host, name) in [("muzo.test", "Muzo Data"), ("limit.test", "Muzo Data 2")] {
            SettingsStubURLProtocol.reply("\(host)/manifest.json", json:
                #"{"id":"com.test.\#(host)","name":"\#(name)","version":"1.0","resources":["search","stream"]}"#)
        }
        SettingsStubURLProtocol.reply("muzo.test/usage", json: #"{"remainingToday":61,"dailyLimit":100}"#)
        SettingsStubURLProtocol.reply("limit.test/search", json: "{}", status: 429, headers: ["Retry-After": "3600"])
        let registry = makeSettingsTestRegistry([
            SourceConfig(id: "a", kind: .addon, label: "Muzo Data", baseUrl: "https://muzo.test"),
            SourceConfig(id: "b", kind: .addon, label: "Muzo Data 2", baseUrl: "https://limit.test"),
            SourceConfig(id: "c", kind: .addon, label: "Altro add-on", baseUrl: "https://gone.test"),
        ])
        _ = try await registry.instance("b")?.search("a song", limit: 5, waitForAll: true, tier: .lossless)
        let model = SourcesModel(registry: registry)
        await model.refreshHealth()
        await model.refreshAllowances()
        XCTAssertEqual(model.addonState(registry.config("a")!)?.kind, .working)
        XCTAssertEqual(model.addonState(registry.config("c")!)?.kind, .refused)

        let host = settingsHostAndLayOut(NavigationStack {
            SourcesList(model: model, metered: false, editing: .constant(nil),
                        editingLibrary: .constant(nil), confirmJioSaavn: .constant(false), tester: { _, _ in })
        }.settingsTestEnvironment(makeSettingsTestApp(settings: makeSettingsTestSettings())))
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let picture = XCTAttachment(image: image)
        picture.name = "sources-state-it"
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testAnAddonCanBeSwitchedOffAndYouTubeCannot() {
        let addon = SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test")
        let model = SourcesModel(registry: makeSettingsTestRegistry([addon]))
        XCTAssertFalse(model.setEnabled(addon, false))
        XCTAssertEqual(model.registry.config("a")?.enabled, false)
        let youtube = model.fixed.first { $0.kind == .youtube }!
        XCTAssertFalse(SourcesModel.hasSwitch(youtube))
        XCTAssertFalse(SourcesModel.isEditable(youtube))
    }

    // MARK: JioSaavn

    func testTurningJioSaavnOnAsksFirstThenEnablesIt() {
        let model = SourcesModel(registry: makeSettingsTestRegistry())
        let jioSaavn = model.fixed.first { $0.kind == .jioSaavn }!
        XCTAssertFalse(jioSaavn.enabled, "off until opted into")
        XCTAssertEqual(SourcesModel.statusLine(jioSaavn, health: nil), L10n.jiosaavnMismatchWarning)
        XCTAssertTrue(model.setEnabled(jioSaavn, true), "needs the warning confirmed")
        XCTAssertEqual(model.registry.config(jioSaavn.id)?.enabled, false)
        model.confirmJioSaavn()
        XCTAssertEqual(model.registry.config(jioSaavn.id)?.enabled, true)
        // Switching it off again needs no warning.
        XCTAssertFalse(model.setEnabled(model.registry.config(jioSaavn.id)!, false))
    }

    // MARK: Legacy JS modules

    /// A stored module still runs and is listed, editable and removable; there is no way to add
    /// one (the add row makes an addon).
    func testAStoredLegacyModuleIsListedEditableAndRemovable() {
        let module = SourceConfig(id: "m", kind: .customModule, label: "Old module", baseUrl: "https://modules.test/index.json")
        let registry = makeSettingsTestRegistry([module])
        let model = SourcesModel(registry: registry)
        XCTAssertEqual(model.addons.map(\.id), ["m"])
        XCTAssertTrue(SourcesModel.isEditable(module))
        XCTAssertTrue(SourcesModel.hasSwitch(module))
        let editor = AddonEditorModel(registry: registry, config: module)
        XCTAssertFalse(editor.isNew)
        XCTAssertEqual(editor.title, "Old module")
        editor.remove()
        XCTAssertNil(registry.config("m"))
    }

    // MARK: WebDAV and SMB

    func testServerEditorsOpenOnTheSavedValuesAndSaveTrimmed() {
        let settings = makeSettingsTestSettings()
        XCTAssertEqual(RemoteLibraryKind.webDAV.summary(settings), L10n.webdavNotConfigured)
        XCTAssertEqual(RemoteLibraryKind.smb.summary(settings), L10n.smbNotConfigured)

        XCTAssertFalse(RemoteLibraryKind.smb.canSubmit(["nas.local", "", "", "", ""]))
        XCTAssertTrue(RemoteLibraryKind.smb.canSubmit(["nas.local", "Music", "", "", ""]))
        RemoteLibraryKind.smb.save([" nas.local ", "Music", "Albums", "me", " pw "], to: settings)
        XCTAssertTrue(RemoteLibraryKind.smb.isConfigured(settings))
        XCTAssertEqual(RemoteLibraryKind.smb.summary(settings), "nas.local · Music · me")
        XCTAssertEqual(RemoteLibraryKind.smb.fields(settings).map(\.value), ["nas.local", "Music", "Albums", "me", " pw "])

        XCTAssertFalse(RemoteLibraryKind.webDAV.canSubmit(["", "u", "p"]))
        RemoteLibraryKind.webDAV.save(["https://dav.test/music", "", "pw"], to: settings)
        XCTAssertEqual(RemoteLibraryKind.webDAV.summary(settings), settings.webdavUrl)
        RemoteLibraryKind.webDAV.disconnect(settings)
        XCTAssertFalse(RemoteLibraryKind.webDAV.isConfigured(settings))
    }

    func testATestSaysConnectedOrWhyNot() async {
        struct Refused: LocalizedError { var errorDescription: String? { "login refused" } }
        let ok = await remoteLibraryTestResult(.smb, values: []) { _, _ in }
        XCTAssertEqual(ok.message, L10n.connected)
        XCTAssertTrue(ok.ok)
        let failed = await remoteLibraryTestResult(.webDAV, values: []) { _, _ in throw Refused() }
        XCTAssertEqual(failed.message, L10n.webdavTestFailed("login refused"))
        XCTAssertFalse(failed.ok)
    }

    // MARK: Rendering

    /// Rows only drag in edit mode; a list that never enters it has an onMove nothing can fire.
    func testTheAddonsListIsInEditModeSoItsRowsCanBeDragged() throws {
        let app = makeSettingsTestApp(settings: makeSettingsTestSettings())
        let registry = makeSettingsTestRegistry([
            SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test"),
            SourceConfig(id: "b", kind: .addon, label: "B", baseUrl: "https://b.test"),
        ])
        let host = settingsHostAndLayOut(NavigationStack {
            SourcesList(model: SourcesModel(registry: registry), metered: false, editing: .constant(nil),
                        editingLibrary: .constant(nil), confirmJioSaavn: .constant(false), tester: { _, _ in })
        }.settingsTestEnvironment(app))
        let list = try XCTUnwrap(host.view.allSubviews.compactMap { $0 as? UICollectionView }.first, "the sources are a List")
        XCTAssertTrue(list.isEditing)
    }

    func testTheScreenAndItsEditorsRender() {
        let settings = makeSettingsTestSettings()
        settings.configureSMB(host: "nas.local", share: "Music", basePath: "", username: "", password: "")
        let app = makeSettingsTestApp(settings: settings)
        let registry = makeSettingsTestRegistry([
            SourceConfig(id: "a", kind: .addon, label: "A", baseUrl: "https://a.test"),
            SourceConfig(id: "b", kind: .addon, label: "B", baseUrl: "https://b.test"),
        ])
        settingsHostAndLayOut(NavigationStack {
            SourcesList(model: SourcesModel(registry: registry), metered: false, editing: .constant(nil),
                        editingLibrary: .constant(nil), confirmJioSaavn: .constant(false), tester: { _, _ in })
        }.settingsTestEnvironment(app))
        settingsHostAndLayOut(NavigationStack { SourcesScreen() }.settingsTestEnvironment(app))
        settingsHostAndLayOut(AddonEditorSheet(model: AddonEditorModel(registry: registry, config: SourceConfig(kind: .addon))))
        settingsHostAndLayOut(ServerEditorSheet(kind: .smb, fields: RemoteLibraryKind.smb.fields(settings), test: { _ in }, onSave: { _ in }))
    }
}
