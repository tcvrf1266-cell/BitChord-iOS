import XCTest
@testable import AudioDSP

final class HeadphoneCurveFileTests: XCTestCase {
    private func db(_ file: HeadphoneCurveFile?, at hz: Double) -> Double {
        file?.points.min { abs(log($0.hz / hz)) < abs(log($1.hz / hz)) }?.db ?? .nan
    }

    /// AutoEq's own file for the WH-1000XM4, cut short.
    func testReadsAutoEqsParametricFile() {
        let file = HeadphoneCurveFile(text: """
            Preamp: -6.1 dB
            Filter 1: ON LSC Fc 105 Hz Gain -4.2 dB Q 0.70
            Filter 2: ON PK Fc 143 Hz Gain -5.2 dB Q 1.10
            Filter 3: ON PK Fc 2289 Hz Gain 6.1 dB Q 1.57
            """)
        XCTAssertNil(file?.name)
        XCTAssertEqual(db(file, at: 20), -4.2, accuracy: 0.3, "the shelf alone")
        XCTAssertEqual(db(file, at: 2_289), 6.1, accuracy: 0.2)
        XCTAssertLessThan(db(file, at: 143), -6)
        XCTAssertEqual(db(file, at: 20_000), 0, accuracy: 0.3)
    }

    func testReadsWhatOtherProgramsWriteDifferently() {
        let file = HeadphoneCurveFile(text: "\u{FEFF}# Name: Demo IEM\r\nFilter: ON PEQ Fc 3,2 kHz Gain 3,4 dB Q 2,5\r\nFilter 2: OFF PK Fc 500 Hz Gain 8 dB Q 2\r\n"
            + "Filter 3: ON LP Fc 90 Hz\r\n")
        XCTAssertEqual(file?.name, "Demo IEM")
        XCTAssertEqual(db(file, at: 3_200), 3.4, accuracy: 0.1)
        XCTAssertEqual(db(file, at: 500), 0, accuracy: 0.2, "switched off")
    }

    func testReadsAGraphicLine() {
        let file = HeadphoneCurveFile(text: "GraphicEQ: 20 -9.9; 1000 0.5; 200 -3")
        XCTAssertEqual(file?.points, [.init(hz: 20, db: -9.9), .init(hz: 200, db: -3), .init(hz: 1_000, db: 0.5)])
    }

    func testReadsAPowerampPreset() {
        let file = HeadphoneCurveFile(text: """
            [{"name":"Harman","preamp":-4.5,"bands":[
              {"type":0,"frequency":12000,"q":0.7,"gain":9},
              {"type":4,"frequency":90,"q":0.71,"gain":4.0},
              {"type":3,"frequency":1500,"q":1.8,"gain":-1.5}]}]
            """)
        XCTAssertEqual(file?.name, "Harman")
        XCTAssertEqual(db(file, at: 20), 4, accuracy: 0.3)
        XCTAssertEqual(db(file, at: 1_500), -1.5, accuracy: 0.1)
        XCTAssertEqual(db(file, at: 12_000), 0, accuracy: 0.1, "a kind the equalizer has no use for")
    }

    func testAFileWithoutACurveIsRefused() {
        for text in ["", "just words", "{ broken", "[]", #"{"bands":[]}"#, "Preamp: -6 dB", "Filter 1: ON PK Fc 100 Hz Gain 0 dB Q 1",
                     "Filter 1: ON PK Fc nan Hz Gain inf dB Q 1", "GraphicEQ: 20 0; 200 0", "frequency,raw\n20,70.1\n"] {
            XCTAssertNil(HeadphoneCurveFile(text: text), text)
        }
        XCTAssertNil(HeadphoneCurveFile(Data(count: HeadphoneCurveFile.maxBytes + 1)))
    }
}
