import SwiftUI
import XCTest
@testable import BitChord

/// Equalizer → Headphone correction → Choose a file.
final class HeadphoneCurveImportTests: XCTestCase {
    private func file(_ name: String, _ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = url.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    /// A shelf where the equalizer has its own comes back as that slider, the others near zero.
    func testAFilesCurveLandsOnTheSevenBands() throws {
        let url = try file("HD 600.txt", "Preamp: -6 dB\nFilter 1: ON LSC Fc 60 Hz Gain 6.0 dB Q 1.0\n")
        let found = try XCTUnwrap(AutoEqProfile.correction(inFileAt: url))
        XCTAssertEqual(found.name, "HD 600")
        XCTAssertEqual(found.bands.count, 7)
        XCTAssertEqual(found.bands[0], 6, accuracy: 0.5)
        for band in found.bands.dropFirst() { XCTAssertEqual(band, 0, accuracy: 0.5) }
    }

    func testAnotherFileIsRefused() throws {
        XCTAssertNil(AutoEqProfile.correction(inFileAt: try file("notes.txt", "buy milk")))
    }

    /// The choice of a file comes before the list, which the test does without.
    @MainActor
    func testTheSheetOffersAFile() async {
        await enableAccessibilityTree()
        LanguageBundle.override = "it"
        addTeardownBlock { @MainActor in LanguageBundle.override = nil }
        let app = makeSettingsTestApp(settings: makeSettingsTestSettings())
        let host = hostInScene(AutoEqSheet().settingsTestEnvironment(app), test: self)
        try? await Task.sleep(for: .seconds(1))
        attachPicture(of: host.view, named: "headphone-curve-sheet")
        XCTAssertTrue(host.view.renderedLabels.contains { $0.contains(L10n.autoEqFile) }, "\(host.view.renderedLabels)")
    }
}
