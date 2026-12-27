import Foundation
import XCTest

// Feeds the parsers what a server, an add-on or a stranger's lyrics could send: copies of the
// fixtures, bent a little differently each time. Nothing is checked but that the app would still be
// running, since an overflow or an index out of range ends it. The same seed always bends the same
// way, and each input is written to $TMPDIR/bend-<name> before it is read, so a crash leaves behind
// what caused it.

/// SplitMix64, so that a run can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func one(in chances: Int) -> Bool { Int.random(in: 0..<chances, using: &self) == 0 }
}

private let strangeValues: [Any] = [
    1e300, -1e300, 9.3e18, Int.max, Int.min, 9_000_000_000_000_000_000, 99_999_999_999_999_999, 0, -1, 0.5, true, NSNull(),
    [Any](), [String: Any](), "", " ", "-", ":", "null", "nan", "inf", "-1", "99999999999999999", "99999999999999999999",
    "1:2:3:4:5", "9000000000000000000:59", "\u{0}", "é\u{301}👩‍👩‍👧",
]

private let strangeText = [
    "9223372036854775807", "9000000000000000000", "99999999999999999", "99999999999999999999", "9999999999999", "4294967296", "1e999", "-1", "00",
    "", "[", "]", "<", ">", "(", ")", "</", "<br", "/", "\\", "\"", ":", ",", ".", "&", "&#", "&#x110000;", "\n", "\r\n", "\u{0}", "\u{202e}",
    "👩‍👩‍👧", "PT", "$Number%05d$", "$Number%999999d$",
]

func bent(_ value: Any, chances: Int, _ random: inout SeededGenerator) -> Any {
    if random.one(in: chances) {
        if let text = value as? String, random.one(in: 6) { return bent(text: text, &random) }
        return strangeValues.randomElement(using: &random)!
    }
    if let object = value as? [String: Any] {
        var out: [String: Any] = [:]
        for key in object.keys.sorted() where !random.one(in: chances * 2) { out[key] = bent(object[key]!, chances: chances, &random) }
        return out
    }
    if let list = value as? [Any] {
        let out = list.map { bent($0, chances: chances, &random) }
        return !out.isEmpty && random.one(in: chances) ? Array(out.prefix(Int.random(in: 0..<out.count, using: &random))) : out
    }
    return value
}

func bent(text: String, _ random: inout SeededGenerator) -> String {
    var scalars = Array(text.unicodeScalars)
    for _ in 0..<Int.random(in: 1...6, using: &random) {
        let strange = Array(strangeText.randomElement(using: &random)!.unicodeScalars)
        guard !scalars.isEmpty else { scalars = strange; continue }
        let at = Int.random(in: 0..<scalars.count, using: &random)
        switch Int.random(in: 0..<5, using: &random) {
        case 0: scalars.removeSubrange(at..<min(scalars.count, at + Int.random(in: 1...40, using: &random)))
        case 1: scalars.insert(contentsOf: strange, at: at)
        case 2: scalars.removeSubrange(at...)
        case 3: // the next number becomes another
            guard let digits = scalars[at...].firstIndex(where: { ("0"..."9").contains($0) }) else { continue }
            let end = scalars[digits...].firstIndex { !("0"..."9").contains($0) } ?? scalars.count
            scalars.replaceSubrange(digits..<end, with: strange)
        default:
            let copied = Array(scalars[at..<min(scalars.count, at + Int.random(in: 1...200, using: &random))])
            scalars.insert(contentsOf: copied, at: Int.random(in: 0...scalars.count, using: &random))
        }
    }
    var out = String.UnicodeScalarView()
    out.append(contentsOf: scalars)
    return String(out)
}

func bent(bytes: Data, _ random: inout SeededGenerator) -> Data {
    var out = [UInt8](bytes)
    for _ in 0..<Int.random(in: 1...4, using: &random) where !out.isEmpty {
        // Half of the time near the front, where a container keeps its sizes.
        let at = Int.random(in: 0..<(Bool.random(using: &random) ? min(out.count, 400) : out.count), using: &random)
        let field = at..<min(out.count, at + [1, 2, 4, 8].randomElement(using: &random)!)
        switch Int.random(in: 0..<5, using: &random) {
        case 0: out.replaceSubrange(field, with: field.map { _ in 0xFF })
        case 1: out.replaceSubrange(field, with: field.map { _ in 0 })
        case 2: out.removeSubrange(at...)
        case 3: out.removeSubrange(field)
        default: out.insert(contentsOf: Array(out[at..<min(out.count, at + 32)]), at: at)
        }
    }
    return Data(out)
}

enum BentInput { case json, text, bytes }

/// This module's fixtures whose names end in one of `endings`, but for the few longest.
func bendable(_ endings: String...) -> [Data] {
    let folder = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.sorted().filter { name in endings.contains(where: name.hasSuffix) }
        .compactMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
        .filter { $0.count < 200_000 }
}

/// Reads bent copies of `inputs` with `read` for `BEND_SECONDS` (3 unless said).
func bend(_ name: String, _ inputs: [Data], as kind: BentInput, _ read: (Data, String) -> Void) throws {
    XCTAssertFalse(inputs.isEmpty)
    let environment = ProcessInfo.processInfo.environment
    let end = Date().addingTimeInterval(environment["BEND_SECONDS"].flatMap(Double.init) ?? 3)
    let kept = URL(fileURLWithPath: environment["TMPDIR"] ?? "/tmp").appendingPathComponent("bend-\(name)")
    let objects = kind == .json ? try inputs.map { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) } : []
    var count = 0
    while Date() < end {
        var random = SeededGenerator(state: UInt64(count) &* 1_000_003)
        let index = count % inputs.count
        let data: Data
        switch kind {
        case .json: data = try JSONSerialization.data(
            withJSONObject: bent(objects[index], chances: [8, 40, 300].randomElement(using: &random)!, &random), options: .fragmentsAllowed)
        case .text: data = Data(bent(text: String(decoding: inputs[index], as: UTF8.self), &random).utf8)
        case .bytes: data = bent(bytes: inputs[index], &random)
        }
        try data.write(to: kept)
        let started = Date()
        read(data, String(decoding: data, as: UTF8.self))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "input \(count) took too long; it is in \(kept.path)")
        count += 1
    }
    try FileManager.default.removeItem(at: kept)
}
