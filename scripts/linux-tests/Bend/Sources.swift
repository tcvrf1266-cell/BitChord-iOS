import BitChordCore
import XCTest
@testable import Sources

final class BentInputTests: XCTestCase {
    func testManifests() throws {
        // Without the XML declaration: Linux's own parser, not the app, crashes on a bent one.
        let manifests = bendable(".mpd").map { Data(String(decoding: $0, as: UTF8.self).replacing(#/<\?xml.*?\?>/#, with: "").utf8) }
        let url = URL(string: "https://x.test/a/b.mpd?x=1")!
        try bend("dash", manifests, as: .text) { data, _ in
            guard let manifest = try? DashManifest.parse(data, url: url) else { return }
            _ = try? DashToHLS.convert(manifest, atmosAllowed: true)
            for track in manifest.tracks { _ = DashToHLS.playlist(for: track) }
        }
    }

    func testAnswers() throws {
        let answers = [
            #"{"url":"https://a.test/x.flac","format":"flac","quality":"24-bit / 96 kHz FLAC 1411 kbps","sampleRate":96,"bitDepth":24,"bitrate":1411}"#,
            #"{"id":"a","name":"A","version":"1.0","resources":["search","stream"],"settings":[{"key":"q","type":"select","options":["a","b"],"default":"a"}]}"#,
            #"{"tracks":[{"id":"1","title":"T","artist":"A","album":"B","duration":212,"artworkURL":"https://a.test/x.jpg","isrc":"X","format":"flac"}]}"#,
            #"{"streamUrl":"https://a.test/x","track":{"mimeType":"audio/flac","audioQuality":"HI_RES","bitrate":1411,"sampleRate":96,"bitDepth":24}}"#,
            #"{"used":3,"limit":100,"remaining":97,"resetsAt":1790000000}"#,
        ].map { Data($0.utf8) }
        let decoder = JSONDecoder()
        try bend("sources", answers + bendable(".json"), as: .json) { data, text in
            if let stream = try? decoder.decode(AddonStream.self, from: data) {
                _ = (stream.sampleRateHz, stream.bits, stream.kbps, stream.transport)
            }
            _ = try? decoder.decode(AddonSearchResponse.self, from: data)
            _ = try? decoder.decode(AddonManifest.self, from: data)
            _ = try? decoder.decode(AddonAllowance.self, from: data)
            _ = try? decoder.decode(ModuleStreamResponse.self, from: data)
            _ = try? decoder.decode(ModuleSearchResponse.self, from: data)
            _ = JioSaavnService.parseSearch(data)
            _ = JioSaavnService.parseDetails(data)
            _ = try? ModuleIndex.parseModules(data)
            _ = JSONValue.parse(data)?.queryValue
            _ = TrackMatcher.parseTitle(String(text.prefix(300)), artist: "x")
            _ = SourceRegistry.parseTrackKey(text)
        }
    }
}
