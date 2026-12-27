import XCTest
@testable import NetworkLibrary

final class BentInputTests: XCTestCase {
    private struct Memory: EmbeddedArt.Reader {
        let data: Data
        var size: Int64 { Int64(data.count) }
        func read(offset: Int64, length: Int) -> Data {
            guard offset >= 0, offset < size, length > 0 else { return Data() }
            return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + length))
        }
        func close() {}
    }

    /// Bytes of a file with a cover in it: `value` big-endian, `text`, then whatever follows.
    private func number(_ value: Int, _ bytes: Int = 4) -> Data { Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    private func box(_ type: String, _ body: Data) -> Data { number(8 + body.count) + Data(type.utf8) + body }

    private func page(_ body: Data) -> Data {
        let sizes = Data(repeating: 255, count: body.count / 255) + Data([UInt8(body.count % 255)])
        return Data("OggS".utf8) + Data(count: 22) + Data([UInt8(sizes.count)]) + sizes + body
    }

    func testCovers() throws {
        let image = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4])
        let frame = Data([0]) + Data("image/jpeg\0".utf8) + Data([3]) + Data("d\0".utf8) + image
        let frames = Data("TIT2".utf8) + number(3) + Data(count: 2) + Data([0, 65, 66]) + Data("APIC".utf8) + number(frame.count) + Data(count: 2) + frame
        let mp3 = Data("ID3".utf8) + Data([3, 0, 0]) + number(frames.count) + frames
        var picture = number(3) + number(10) + Data("image/jpeg".utf8)
        picture += number(1) + Data("d".utf8) + Data(count: 16) + number(image.count) + image
        let flac = Data("fLaC".utf8) + Data([0]) + number(34, 3) + Data(count: 34) + Data([0x86]) + number(picture.count, 3) + picture
        let items = box("ilst", box("covr", box("data", number(13) + number(0) + image)))
        let m4a = box("ftyp", Data("M4A \0\0\0\0".utf8)) + box("moov", box("mvhd", Data(count: 16)) + box("udta", box("meta", Data(count: 4) + items)))
        let field = Data("METADATA_BLOCK_PICTURE=\(picture.base64EncodedString())".utf8)
        let tags = Data("OpusTags".utf8) + Data([1, 0, 0, 0, 88, 1, 0, 0, 0, UInt8(field.count), 0, 0, 0]) + field
        let opus = page(Data("OpusHead".utf8) + Data(count: 11)) + page(tags)
        let files = [mp3, flac, m4a, opus]
        for file in files { XCTAssertEqual(EmbeddedArt.extract(Memory(data: file))?.bytes, image) }
        try bend("covers", files, as: .bytes) { data, _ in _ = EmbeddedArt.extract(Memory(data: data)) }
    }

    func testListings() throws {
        // Without the XML declaration, as in the DASH manifests' test.
        let listings = bendable(".xml").map { Data(String(decoding: $0, as: UTF8.self).replacing(#/<\?xml.*?\?>/#, with: "").utf8) }
        try bend("listings", listings, as: .text) { _, text in
            _ = WebDavClient.parseMultistatus(xml: text, dirUrl: "https://cloud.example.com/Music")
        }
    }
}
