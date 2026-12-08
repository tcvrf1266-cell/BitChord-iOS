// DownloadedAudioInspector.swift — Inspects local audio files on disk to report codec, sample rate, bit depth, bitrate, size, and quality tier.
import AVFoundation
import BitChordCore
import CoreMedia
import Foundation
import OSLog
import PlaybackPolicy

private let inspectorLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQuality")

/// Normalized quality tier for a downloaded or locally imported track.
enum DownloadedQualityTier: String, CaseIterable, Identifiable, Hashable, Sendable {
    case hiResLossless = "Hi-Res Lossless"
    case lossless = "Lossless"
    case dolbyAtmos = "Dolby Atmos"
    case high = "High Quality"
    case standard = "Standard"
    case unknown = "Unknown"

    var id: String { rawValue }

    /// The tier's name in the app's language.
    var displayName: String {
        switch self {
        case .hiResLossless: return L10n.qualityTierHiResLossless
        case .lossless: return L10n.lossless
        case .dolbyAtmos: return "Dolby Atmos"
        case .high: return L10n.qualityTierHigh
        case .standard: return L10n.standard
        case .unknown: return L10n.qualityTierUnknown
        }
    }

    var shortLabel: String {
        switch self {
        case .hiResLossless: return "Hi-Res"
        case .lossless: return "Lossless"
        case .dolbyAtmos: return "Dolby Atmos"
        case .high: return L10n.qualityTierHighShort
        case .standard: return L10n.standard
        case .unknown: return L10n.qualityTierUnknown
        }
    }

    var symbol: String {
        switch self {
        case .hiResLossless, .lossless: return "waveform"
        case .dolbyAtmos: return "hifispeaker.2.fill"
        case .high, .standard: return "music.note"
        case .unknown: return "questionmark.circle"
        }
    }

    var sortOrder: Int {
        switch self {
        case .hiResLossless: return 0
        case .lossless: return 1
        case .dolbyAtmos: return 2
        case .high: return 3
        case .standard: return 4
        case .unknown: return 5
        }
    }

    var isLosslessOrImmersive: Bool {
        self == .hiResLossless || self == .lossless || self == .dolbyAtmos
    }
}

/// Measured and fallback technical audio properties for a saved or local track.
struct DownloadedAudioSpecs: Hashable, Sendable {
    let codec: String?
    let container: String?
    let sampleRateHz: Int?
    let bitDepth: Int?
    let bitrateKbps: Int?
    let channels: Int?
    let fileSizeBytes: Int64?
    let recordedBadge: String?

    var isLossless: Bool {
        if let codec {
            return StreamFormat.losslessCodecs.contains(codec) || codec == "lpcm"
        }
        guard let badge = recordedBadge?.uppercased() else { return false }
        return badge.contains("FLAC") || badge.contains("ALAC") || badge.contains("WAV")
    }

    var isDolbyAtmos: Bool {
        if let codec {
            return StreamFormat.dolbyAtmosCodecs.contains(codec) || codec == "ec-3"
        }
        return recordedBadge?.uppercased().contains("DOLBY") == true
    }

    var isHiRes: Bool {
        isLossless && ((bitDepth ?? 0) > 16 || (sampleRateHz ?? 0) > 48_000)
    }

    var tier: DownloadedQualityTier {
        if isDolbyAtmos { return .dolbyAtmos }
        if isHiRes { return .hiResLossless }
        if isLossless { return .lossless }
        if let bitrateKbps, bitrateKbps > 0 {
            return bitrateKbps >= NerdStats.hiQualityKbps ? .high : .standard
        }
        if let badge = recordedBadge?.uppercased(), !badge.isEmpty {
            if badge.contains("DOLBY") { return .dolbyAtmos }
            if badge.contains("HI-RES") { return .hiResLossless }
            if badge.contains("FLAC") || badge.contains("ALAC") || badge.contains("WAV") { return .lossless }
            if let kbps = Self.parseKbps(from: badge) {
                return kbps >= NerdStats.hiQualityKbps ? .high : .standard
            }
        }
        return .unknown
    }

    var codecDisplay: String? {
        if isDolbyAtmos { return "Dolby Atmos (E-AC-3 JOC)" }
        guard let codec, !codec.isEmpty else {
            return container?.uppercased()
        }
        if codec == "lpcm" { return "PCM" }
        return codec.uppercased()
    }

    var shortBadge: String? {
        if isDolbyAtmos { return "Dolby Atmos" }
        let upperCodec = codec?.uppercased() ?? container?.uppercased()
        if isHiRes {
            if let upperCodec { return "Hi-Res \(upperCodec)" }
            return "Hi-Res"
        }
        if isLossless {
            if let bitDepth, let sampleRateHz {
                return "\(upperCodec ?? "Lossless") · \(bitDepth)/\(Self.kilohertzString(sampleRateHz))"
            }
            return upperCodec ?? "Lossless"
        }
        if let upperCodec, let bitrateKbps, bitrateKbps > 0 {
            return "\(upperCodec) · \(bitrateKbps)"
        }
        if let recordedBadge, !recordedBadge.isEmpty {
            return recordedBadge
        }
        return upperCodec
    }

    /// Detailed single-line summary combining bit depth, sample rate, codec, bitrate, and size.
    var summaryLine: String {
        var parts: [String] = []
        if isDolbyAtmos {
            parts.append("Dolby Atmos")
        } else if let codec, !codec.isEmpty {
            parts.append(codec == "lpcm" ? "PCM" : codec.uppercased())
        } else if let container, !container.isEmpty {
            parts.append(container.uppercased())
        }
        if let bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if let sampleRateHz {
            parts.append("\(Self.kilohertzString(sampleRateHz)) kHz")
        }
        if let effectiveKbps {
            parts.append("\(effectiveKbps) kbps")
        }
        if let formattedFileSize {
            parts.append(formattedFileSize)
        }
        if parts.isEmpty, let recordedBadge, !recordedBadge.isEmpty {
            return recordedBadge
        }
        return parts.isEmpty ? L10n.qualityDetailsUnavailable : parts.joined(separator: " · ")
    }

    var effectiveKbps: Int? {
        if let bitrateKbps, bitrateKbps > 0 { return bitrateKbps }
        if isLossless, let sampleRateHz, let channels, let bitDepth {
            return sampleRateHz * channels * bitDepth / 1_000
        }
        return recordedBadge.flatMap(Self.parseKbps(from:))
    }

    var formattedSampleRate: String? {
        sampleRateHz.map { "\(Self.kilohertzString($0)) kHz" }
    }

    var formattedBitDepth: String? {
        bitDepth.map { "\($0)-bit" }
    }

    var formattedBitrate: String? {
        effectiveKbps.map { "\($0) kbps" }
    }

    var formattedChannels: String? {
        guard let channels, channels > 0 else { return nil }
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1 Surround"
        case 8: return "7.1 Surround"
        default: return "\(channels) channels"
        }
    }

    var formattedFileSize: String? {
        guard let fileSizeBytes, fileSizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    static func kilohertzString(_ hz: Int) -> String {
        let formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(hz) / 1_000.0)
        return formatted.hasSuffix(".0") ? String(formatted.dropLast(2)) : formatted
    }

    static func parseKbps(from badge: String) -> Int? {
        let pattern = #"(\d{2,5})\s*kbps"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: badge, range: NSRange(badge.startIndex..., in: badge)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: badge) else {
            return nil
        }
        return Int(badge[range])
    }

    static func inferredCodec(fromBadge badge: String?, extension ext: String?) -> String? {
        if let upper = badge?.uppercased() {
            if upper.contains("DOLBY") { return "eac3-joc" }
            if upper.contains("FLAC") { return "flac" }
            if upper.contains("ALAC") { return "alac" }
            if upper.contains("AAC") { return "aac" }
            if upper.contains("OPUS") { return "opus" }
            if upper.contains("MP3") { return "mp3" }
            if upper.contains("WAV") { return "wav" }
        }
        switch ext?.lowercased() {
        case "flac": return "flac"
        case "wav": return "wav"
        case "mp3": return "mp3"
        case "aiff", "aif": return "aiff"
        default: return nil
        }
    }

    /// Synchronous metadata-based specs used as an immediate placeholder or fallback.
    static func fallback(for song: Song, fileURL: URL? = nil, fileSize: Int64? = nil) -> DownloadedAudioSpecs {
        let uriURL = song.localUri.flatMap(URL.init(string:))
        let ext = (fileURL ?? uriURL)?.pathExtension.lowercased().nilIfEmpty
        return DownloadedAudioSpecs(
            codec: inferredCodec(fromBadge: song.downloadFormat, extension: ext),
            container: ext,
            sampleRateHz: nil,
            bitDepth: nil,
            bitrateKbps: song.downloadFormat.flatMap(parseKbps(from:)),
            channels: nil,
            fileSizeBytes: fileSize,
            recordedBadge: song.downloadFormat
        )
    }
}

/// Asynchronous inspector reading actual codec, sample rate, bit depth, bitrate, and size from local audio files.
actor DownloadedAudioInspector {
    static let shared = DownloadedAudioInspector()

    private var cache: [String: DownloadedAudioSpecs] = [:]
    private static let parallelReads = 4

    func inspect(_ song: Song, fileURL: URL?) async -> DownloadedAudioSpecs {
        do {
            try Task.checkCancellation()
            let resolvedURL = fileURL ?? song.localUri.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
            let ext = resolvedURL?.pathExtension.lowercased().nilIfEmpty
            let attrs = resolvedURL.flatMap { url -> (size: Int64, modified: TimeInterval)? in
                guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                      let info = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)) else {
                    return nil
                }
                let size = (info[.size] as? NSNumber)?.int64Value ?? 0
                let mtime = (info[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                return (size, mtime)
            }
            let cacheKey = "\(song.videoId)|\(resolvedURL?.path(percentEncoded: false) ?? "")|\(attrs?.modified ?? 0)|\(song.downloadFormat ?? "")"
            if let cached = cache[cacheKey] {
                return cached
            }

            let specs = await readSpecs(url: resolvedURL, ext: ext, fileSize: attrs?.size, recordedBadge: song.downloadFormat)
            cache[cacheKey] = specs
            return specs
        } catch is CancellationError {
            return fallbackSpecs(song: song, url: fileURL, fileSize: nil)
        } catch {
            inspectorLog.error("Failed inspecting downloaded track \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return fallbackSpecs(song: song, url: fileURL, fileSize: nil)
        }
    }

    func inspectAll(_ songs: [(song: Song, fileURL: URL?)]) async -> [String: DownloadedAudioSpecs] {
        do {
            try Task.checkCancellation()
            var output: [String: DownloadedAudioSpecs] = [:]
            output.reserveCapacity(songs.count)
            // A few files at a time: a whole library opened at once is hundreds of decoders, and
            // the phone heats up for a sheet that shows a dozen rows.
            await withTaskGroup(of: (String, DownloadedAudioSpecs).self) { group in
                var next = 0
                while next < songs.count, next < Self.parallelReads {
                    let item = songs[next]
                    next += 1
                    group.addTask { (item.song.videoId, await self.inspect(item.song, fileURL: item.fileURL)) }
                }
                while let result = await group.next() {
                    output[result.0] = result.1
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if next < songs.count {
                        let item = songs[next]
                        next += 1
                        group.addTask { (item.song.videoId, await self.inspect(item.song, fileURL: item.fileURL)) }
                    }
                }
            }
            return output
        } catch is CancellationError {
            return [:]
        } catch {
            inspectorLog.error("Batch quality inspection failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    private func readSpecs(url: URL?, ext: String?, fileSize: Int64?, recordedBadge: String?) async -> DownloadedAudioSpecs {
        var codec: String?
        var sampleRateHz: Int?
        var bitDepth: Int?
        var channels: Int?
        var bitrateKbps: Int?

        if let url, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            if ext == "flac", let flac = Self.parseFLACStreamInfo(at: url) {
                codec = "flac"
                sampleRateHz = flac.sampleRateHz
                bitDepth = flac.bitDepth
                channels = flac.channels
                if let durationSec = flac.durationSeconds, durationSec > 0, let fileSize, fileSize > 0 {
                    bitrateKbps = Int((Double(fileSize) * 8.0 / durationSec / 1_000.0).rounded())
                }
            }

            let asset = AVURLAsset(url: url)
            do {
                if let track = try await asset.loadTracks(withMediaType: .audio).first {
                    let descriptions = try await track.load(.formatDescriptions)
                    if let description = descriptions.first,
                       let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                        codec = codec ?? Self.codecName(asbd.mFormatID)
                        if sampleRateHz == nil, asbd.mSampleRate > 0 {
                            sampleRateHz = Int(asbd.mSampleRate.rounded())
                        }
                        if channels == nil, asbd.mChannelsPerFrame > 0 {
                            channels = Int(asbd.mChannelsPerFrame)
                        }
                        bitDepth = bitDepth ?? Self.bitDepth(asbd)
                    }
                    if bitrateKbps == nil {
                        let dataRate = try await track.load(.estimatedDataRate)
                        if dataRate > 0 {
                            bitrateKbps = Int((Double(dataRate) / 1_000.0).rounded())
                        }
                    }
                }
            } catch {
                inspectorLog.error("AVURLAsset track read failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }

            if bitrateKbps == nil, let fileSize, fileSize > 0 {
                do {
                    let duration = try await asset.load(.duration)
                    let seconds = CMTimeGetSeconds(duration)
                    if seconds.isFinite && seconds > 0 {
                        bitrateKbps = Int((Double(fileSize) * 8.0 / seconds / 1_000.0).rounded())
                    }
                } catch {
                    inspectorLog.error("Duration read failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        if codec == nil {
            codec = DownloadedAudioSpecs.inferredCodec(fromBadge: recordedBadge, extension: ext)
        }
        if bitrateKbps == nil, let badge = recordedBadge {
            bitrateKbps = DownloadedAudioSpecs.parseKbps(from: badge)
        }

        return DownloadedAudioSpecs(
            codec: codec,
            container: ext,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            bitrateKbps: bitrateKbps,
            channels: channels,
            fileSizeBytes: fileSize,
            recordedBadge: recordedBadge
        )
    }

    private func fallbackSpecs(song: Song, url: URL?, fileSize: Int64?) -> DownloadedAudioSpecs {
        DownloadedAudioSpecs.fallback(for: song, fileURL: url, fileSize: fileSize)
    }

    private static func codecName(_ formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            return "aac"
        case kAudioFormatFLAC: return "flac"
        case kAudioFormatAppleLossless: return "alac"
        case kAudioFormatMPEGLayer3: return "mp3"
        case kAudioFormatOpus: return "opus"
        case kAudioFormatLinearPCM: return "lpcm"
        case kAudioFormatAC3: return "ac-3"
        case kAudioFormatEnhancedAC3: return "ec-3"
        default:
            let bytes = withUnsafeBytes(of: formatID.bigEndian) { Array($0) }
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    private static func bitDepth(_ asbd: AudioStreamBasicDescription) -> Int? {
        switch asbd.mFormatID {
        case kAudioFormatLinearPCM:
            return asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            switch asbd.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: return 16
            case kAppleLosslessFormatFlag_20BitSourceData: return 20
            case kAppleLosslessFormatFlag_24BitSourceData: return 24
            case kAppleLosslessFormatFlag_32BitSourceData: return 32
            default: return asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
            }
        default:
            return nil
        }
    }

    /// Reads FLAC's fixed 34-byte STREAMINFO metadata block directly so 24-bit/hi-res rates are accurate
    /// even when AVFoundation reports compressed FLAC container flags as 0.
    private static func parseFLACStreamInfo(at url: URL) -> (sampleRateHz: Int, channels: Int, bitDepth: Int, durationSeconds: Double?)? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let header = try handle.read(upToCount: 42), header.count >= 42 else { return nil }
            let bytes = [UInt8](header)
            // Stream starts with "fLaC" magic; byte 4 bitmask lower 7 bits = block type (0 = STREAMINFO).
            guard bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43,
                  (bytes[4] & 0x7F) == 0 else {
                return nil
            }
            // Offset 8 + 10 = byte 18 starts the packed 64-bit stream parameters field.
            let sampleRate = (Int(bytes[18]) << 12) | (Int(bytes[19]) << 4) | (Int(bytes[20] & 0xF0) >> 4)
            let channels = Int((bytes[20] & 0x0E) >> 1) + 1
            let bitsPerSample = (Int(bytes[20] & 0x01) << 4 | Int((bytes[21] & 0xF0) >> 4)) + 1
            guard sampleRate > 0, channels > 0, bitsPerSample > 0 else { return nil }
            let totalSamples = (UInt64(bytes[21] & 0x0F) << 32)
                | (UInt64(bytes[22]) << 24)
                | (UInt64(bytes[23]) << 16)
                | (UInt64(bytes[24]) << 8)
                | UInt64(bytes[25])
            let duration = totalSamples > 0 ? Double(totalSamples) / Double(sampleRate) : nil
            return (sampleRate, channels, bitsPerSample, duration)
        } catch {
            inspectorLog.error("FLAC header parse failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
