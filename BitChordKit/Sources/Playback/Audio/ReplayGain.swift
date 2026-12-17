import BitChordCore
import AVFoundation
import Foundation

/// ReplayGain read from a file's own tags, so a file with no YouTube figure (a Files import, a
/// FLAC from an add-on) is still levelled by loudness normalization (Mornye's ReplayGain support).
///
/// The normalizer works in YouTube's terms: `loudnessDb` is how far above YouTube's -14 LUFS
/// target the track sits, and the gain applied is its negative. ReplayGain 2.0 gains level to
/// -18 LUFS instead, so a track's loudness is `-18 - gain` LUFS and its YouTube-style figure is
/// that plus 14. Opus's `R128_TRACK_GAIN` is a Q7.8 gain to -23 LUFS.
public enum ReplayGain {
    /// "-6.48 dB" → -6.48. Nil for text that isn't a finite gain of a plausible size.
    public static func parseGain(_ text: String) -> Double? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasSuffix("db") {
            value = String(value.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        value = value.replacingOccurrences(of: ",", with: ".")
        if value.hasPrefix("+") { value.removeFirst() }
        guard let gain = Double(value), gain.isFinite, abs(gain) <= 60 else { return nil }
        return gain
    }

    /// The YouTube-style loudness figure for a ReplayGain 2.0 gain: the normalizer then applies
    /// `gain + 4` dB, landing the file at -14 LUFS like a YouTube stream.
    public static func loudnessDb(forReplayGain gain: Double) -> Double {
        -18 - gain + 14
    }

    /// The same for an `R128_TRACK_GAIN` value (Q7.8 fixed point, relative to -23 LUFS).
    public static func loudnessDb(forR128Gain raw: Int) -> Double {
        -23 - Double(raw) / 256 + 14
    }

    /// The figure for the file at `url`, from its track gain, else its album gain; nil when it
    /// carries neither. Reads only the tags, through AVFoundation (FLAC Vorbis comments, MP4
    /// and `----:com.apple.iTunes:` atoms).
    public static func loudnessDb(ofFileAt url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        var items = (try? await asset.load(.metadata)) ?? []
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                items += (try? await asset.loadMetadata(for: format)) ?? []
            }
        }
        var tags: [String: String] = [:]
        for item in items {
            guard let name = fieldName(of: item), tags[name] == nil,
                  let value = try? await item.load(.stringValue) else { continue }
            tags[name] = value
        }
        let loudness = loudnessDb(fromTags: tags)
        // Filed under the track being opened (the task-local), so a paste shows whether a file's
        // level came from its own tags or fell back to YouTube's figure.
        if let loudness {
            let used = ["replaygain_track_gain", "r128_track_gain", "replaygain_album_gain"].first { tags[$0] != nil } ?? "?"
            TrackLog.d("Playback", "ReplayGain: \(used)=\(tags[used] ?? "?") → loudness \(String(format: "%.1f", loudness)) dB")
        } else {
            TrackLog.d("Playback", "ReplayGain: no tags in \(url.lastPathComponent)")
        }
        return loudness
    }

    /// The figure from tag values keyed by lowercased field name, track before album.
    public static func loudnessDb(fromTags tags: [String: String]) -> Double? {
        if let gain = tags["replaygain_track_gain"].flatMap(parseGain) { return loudnessDb(forReplayGain: gain) }
        if let raw = tags["r128_track_gain"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
            return loudnessDb(forR128Gain: raw)
        }
        if let gain = tags["replaygain_album_gain"].flatMap(parseGain) { return loudnessDb(forReplayGain: gain) }
        return nil
    }

    private static let fields = ["replaygain_track_gain", "replaygain_album_gain", "r128_track_gain"]

    /// Which of ``fields`` `item` is, if any, from the end of its identifier
    /// ("vorb/REPLAYGAIN_TRACK_GAIN", "itlk/com.apple.iTunes.replaygain_track_gain").
    private static func fieldName(of item: AVMetadataItem) -> String? {
        let identifier = item.identifier?.rawValue.lowercased() ?? ""
        return fields.first { identifier.hasSuffix($0) }
    }
}
