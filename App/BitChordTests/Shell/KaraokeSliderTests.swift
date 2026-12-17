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
