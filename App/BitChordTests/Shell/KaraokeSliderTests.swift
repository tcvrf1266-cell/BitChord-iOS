import AudioDSP
import BitChordCore
import Playback
import XCTest
@testable import BitChord

/// The karaoke slider on a deck's DSP: off centre it needs the processing tap; back at the centre
/// the tap stays until the next song, so dragging through the centre never swaps the audio path.
final class KaraokeSliderTests: XCTestCase {
    private let flac = PlayableItem(song: Song(videoId: "karaokeTrack1", title: "t", artist: "a"),
                                    source: .file(URL(fileURLWithPath: "/dev/null")))

    /// Two windows' estimates meet: the second starts from the first's last sample and ends as its
    /// own; a window that doesn't follow on is left alone.
    func testOneWindowsVoiceCrossesIntoTheNext() {
        let tail = KaraokeStemJob.VoiceTail(frame: 1_000, left: [1, 1, 1], right: [-1, -1, -1])
        var left: [Float] = [0, 0, 0, 0]
        var right: [Float] = [0, 0, 0, 0]
        tail.cross(into: &left, &right, from: 1_000)
        XCTAssertEqual(left, [0.75, 0.5, 0.25, 0])
        XCTAssertEqual(right, [-0.75, -0.5, -0.25, 0])
        tail.cross(into: &left, &right, from: 2_000)
        XCTAssertEqual(left, [0.75, 0.5, 0.25, 0])
    }

    func testOffCentreTheSliderTakesTheTapAndKeepsItUntilTheNextSong() {
        let processor = AudioDSPProcessor(facts: StreamFactsBook())
        processor.apply(AudioDSPSettings(), automix: false)
        XCTAssertFalse(processor.altersSignal(for: flac, loudnessDb: nil), "centred: lossless plays with no tap")

        processor.setKaraokeBalance(0.4)
        XCTAssertEqual(processor.chain.vocals.balance, 0.4)
        XCTAssertTrue(processor.altersSignal(for: flac, loudnessDb: nil))

        processor.setKaraokeBalance(0)
        XCTAssertEqual(processor.chain.vocals.balance, 0)
        XCTAssertTrue(processor.altersSignal(for: flac, loudnessDb: nil), "back at the centre: the tap stays")

        processor.releaseKaraoke()
        XCTAssertFalse(processor.altersSignal(for: flac, loudnessDb: nil), "the next song starts with no tap")
    }
}
