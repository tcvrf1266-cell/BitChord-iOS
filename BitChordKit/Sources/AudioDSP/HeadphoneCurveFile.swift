import Foundation

/// A headphone's correction read from a file the listener has: what AutoEq, squig.link and Equalizer
/// APO write (`Preamp:` and `Filter 1: ON PK Fc 143 Hz Gain -5.2 dB Q 1.10`), AutoEq's `GraphicEQ:`
/// line, and Poweramp's presets (`.json`).
///
/// Whatever the filters, only the curve they add up to is kept: the equalizer has seven bands of its
/// own, and a curve is what can be fitted to them.
public struct HeadphoneCurveFile: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public let hz: Double
        public let db: Double
    }

    /// The name written in the file, where it has one.
    public let name: String?
    /// The curve, low to high. The overall level is left out: the equalizer makes up for its own.
    public let points: [Point]

    /// Files this size are something else; a curve takes a few kilobytes.
    public static let maxBytes = 1_000_000
    /// More filters than anyone's correction has.
    static let maxFilters = 64

    /// Nil when there is no curve in the file, or a flat one.
    public init?(_ data: Data) {
        guard data.count <= Self.maxBytes, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1) else { return nil }
        self.init(text: text)
    }

    public init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        let read = text.hasPrefix("{") || text.hasPrefix("[") ? Self.poweramp(text) : Self.equalizerAPO(text)
        guard let read, read.points.contains(where: { abs($0.db - read.points[0].db) >= 0.1 }) else { return nil }
        name = read.name
        points = read.points
    }

    // MARK: Equalizer APO, AutoEq, squig.link

    private static func equalizerAPO(_ text: String) -> (name: String?, points: [Point])? {
        var name: String?
        var filters: [Filter] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                let note = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if name == nil, note.lowercased().hasPrefix("name:") { name = String(note.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = line[..<colon].lowercased()
            let rest = line[line.index(after: colon)...]
            if label.hasPrefix("graphiceq") {
                let points = graphic(rest)
                return points.count >= 2 ? (name, points) : nil
            }
            if label.hasPrefix("filter"), filters.count < maxFilters, let filter = Filter(apo: rest) { filters.append(filter) }
        }
        return filters.isEmpty ? nil : (name, curve(of: filters))
    }

    /// `20 -9.9; 21 -10.0; …`
    private static func graphic(_ text: Substring) -> [Point] {
        text.split(separator: ";").compactMap { pair in
            let parts = pair.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let hz = number(parts[0]), let db = number(parts[1]), hz > 0 else { return nil }
            return Point(hz: hz, db: db)
        }.sorted { $0.hz < $1.hz }
    }

    // MARK: Poweramp

    /// One preset, or the first of several.
    private static func poweramp(_ text: String) -> (name: String?, points: [Point])? {
        let root = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        let presets = (root as? [[String: Any]]) ?? (root as? [String: Any]).map { [$0] } ?? []
        for preset in presets {
            let filters = (preset["bands"] as? [[String: Any]] ?? []).prefix(maxFilters).compactMap(Filter.init(poweramp:))
            guard !filters.isEmpty else { continue }
            return ((preset["name"] as? String)?.trimmingCharacters(in: .whitespaces), curve(of: filters))
        }
        return nil
    }

    // MARK: Filters

    private struct Filter {
        let slot: EqualizerFilterSlot
        let gainDb: Float
        let q: Float

        private init?(kind: EqualizerFilterKind?, hz: Double?, gain: Double?, q: Double?) {
            guard let kind, let hz, let gain, hz > 0, hz.isFinite, gain.isFinite else { return nil }
            slot = EqualizerFilterSlot(kind: kind, frequencyHz: Float(min(max(hz, 10), 24_000)))
            gainDb = Float(min(max(gain, -30), 30))
            self.q = q.map { Float(min(max($0, 0.1), 30)) } ?? 0.707
        }

        /// `ON PK Fc 143 Hz Gain -5.2 dB Q 1.10`, in any order after the kind.
        init?(apo text: Substring) {
            let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2, words[0].uppercased() == "ON" else { return nil }
            func value(after label: String) -> Double? {
                guard let at = words.firstIndex(where: { $0.lowercased() == label }), at + 1 < words.count else { return nil }
                let kilo = at + 2 < words.count && words[at + 2].lowercased() == "khz"
                return HeadphoneCurveFile.number(words[at + 1]).map { kilo ? $0 * 1_000 : $0 }
            }
            self.init(kind: Self.kind(words[1]), hz: value(after: "fc"), gain: value(after: "gain"), q: value(after: "q"))
        }

        init?(poweramp band: [String: Any]) {
            if let on = band["enabled"] as? Bool, !on { return nil }
            func value(_ keys: String...) -> Double? {
                keys.lazy.compactMap { (band[$0] as? NSNumber)?.doubleValue ?? (band[$0] as? String).flatMap { HeadphoneCurveFile.number($0) } }.first
            }
            let kind: EqualizerFilterKind?
            switch band["type"] {
            // Poweramp numbers its kinds; the ones that aren't a bell or a shelf are left out.
            case let number as NSNumber: kind = [3: .bell, 4: .lowShelf, 5: .highShelf][number.intValue]
            case let text as String: kind = Self.kind(text)
            default: kind = nil
            }
            self.init(kind: kind, hz: value("frequency", "freq"), gain: value("gain"), q: value("q"))
        }

        private static func kind(_ word: String) -> EqualizerFilterKind? {
            switch word.uppercased() {
            case "PK", "PEQ", "PEAK", "PEAKING", "BELL": return .bell
            case "LS", "LSC", "LSQ", "LSH", "LOWSHELF", "LOW_SHELF": return .lowShelf
            case "HS", "HSC", "HSQ", "HSH", "HIGHSHELF", "HIGH_SHELF": return .highShelf
            default: return nil
            }
        }
    }

    /// What the filters add up to, from 20 Hz to 20 kHz.
    private static func curve(of filters: [Filter]) -> [Point] {
        (0..<240).map { index in
            let hz = 20 * pow(1_000, Double(index) / 239)
            let db = filters.reduce(0.0) { $0 + Double(EqualizerCurve.sectionGainDb($1.slot, gainDb: $1.gainDb, q: $1.q, hz: Float(hz))) }
            return Point(hz: hz, db: db)
        }
    }

    /// A number with a point or a comma, as some European exports write it.
    private static func number(_ text: some StringProtocol) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite ? $0 : nil }
    }
}
