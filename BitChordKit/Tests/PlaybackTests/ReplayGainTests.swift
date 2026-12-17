import XCTest
@testable import Playback

/// ReplayGain tags turned into the normalizer's YouTube-style loudness figure.
final class ReplayGainTests: XCTestCase {
    func testParsesTheUsualSpellings() {
        XCTAssertEqual(ReplayGain.parseGain("-6.48 dB"), -6.48)
        XCTAssertEqual(ReplayGain.parseGain("+2.10 dB"), 2.10)
        XCTAssertEqual(ReplayGain.parseGain(" -0,5dB "), -0.5)
        XCTAssertEqual(ReplayGain.parseGain("3"), 3)
    }

    func testRejectsNonsense() {
        XCTAssertNil(ReplayGain.parseGain(""))
        XCTAssertNil(ReplayGain.parseGain("loud"))
        XCTAssertNil(ReplayGain.parseGain("-400 dB"))
    }

    func testAReplayGainTrackLandsAtYouTubesTarget() {
        // A -8 LUFS master carries -10 dB to reach -18 LUFS; YouTube calls it 6 dB over -14.
        XCTAssertEqual(ReplayGain.loudnessDb(forReplayGain: -10), 6, accuracy: 1e-9)
        // R128 gain of -10 dB (Q7.8) to -23 LUFS: a -13 LUFS track, 1 dB over -14.
        XCTAssertEqual(ReplayGain.loudnessDb(forR128Gain: -2560), 1, accuracy: 1e-9)
    }

    func testTrackGainBeatsAlbumGain() {
        let tags = ["replaygain_album_gain": "-3 dB", "replaygain_track_gain": "-7 dB"]
        XCTAssertEqual(ReplayGain.loudnessDb(fromTags: tags), 3)
        XCTAssertEqual(ReplayGain.loudnessDb(fromTags: ["replaygain_album_gain": "-3 dB"]), -1)
        XCTAssertNil(ReplayGain.loudnessDb(fromTags: ["title": "Song"]))
    }
}
