import XCTest
@testable import Canvas

final class BentInputTests: XCTestCase {
    func testPlaylists() throws {
        let base = URL(string: "https://x.test/a.m3u8")!
        try bend("canvas-hls", bendable(".m3u8"), as: .text) { _, text in
            _ = HLSClipAssembler.pick(HLSClipAssembler.variants(master: text, base: base))
            if let parts = HLSClipAssembler.parts(media: text, base: base) { _ = HLSClipAssembler.coalesce(parts) }
        }
    }

    func testAnswers() throws {
        try bend("canvas-json", bendable(".json"), as: .json) { _, text in
            _ = SpotifyCanvasQuery.parse(text)
            _ = CommunityCanvas.parse(text)
            _ = CanvasJSON.parse(text)
        }
    }

    func testSpotifyMessages() throws {
        let message = Data([10, 60, 10, 3, 97, 98, 99, 18, 40]) + Data(repeating: 104, count: 40)
        try bend("canvas-proto", [message], as: .bytes) { data, _ in
            _ = SpotifyCanvas.decodeCanvasResponse(data)
            _ = SpotifyCanvas.decodeCanvas(data)
        }
    }
}
