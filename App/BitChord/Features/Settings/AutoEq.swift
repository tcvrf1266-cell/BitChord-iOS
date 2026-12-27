import AudioDSP
import BitChordCore
import Foundation
import SwiftUI

// Headphone correction from the AutoEq project (github.com/jaakkopasanen/AutoEq): its index of
// measured headphones, kept on disk and refreshed weekly, searched on the device; a pick's
// GraphicEQ curve fitted to the equalizer's seven bands.

/// One measured headphone in AutoEq's index.
struct AutoEqEntry: Hashable, Identifiable, Sendable {
    /// "Sony WH-1000XM4 (ANC Off)".
    let name: String
    /// The result folder under `results/`, decoded: "oratory1990/over-ear/Sony WH-1000XM4".
    let path: String
    /// Who measured it: "oratory1990", "crinacle"…
    let source: String
    /// The rig, where AutoEq names one: "GRAS 43AG-7".
    let rig: String?
    /// The name folded for search: lowercase, no accents.
    let folded: String

    var id: String { path }

    /// The source in words, with the rig where there is one.
    var measuredBy: String { rig.map { "\(source) · \($0)" } ?? source }

    /// Measurements AutoEq itself recommends first.
    var sourceRank: Int {
        switch source.lowercased() {
        case "oratory1990": return 0
        case "crinacle": return 1
        case "rtings": return 2
        case "innerfidelity": return 3
        case "hypethesonics": return 4
        default: return 5
        }
    }
}

/// AutoEq's index: in memory once read, on disk between launches, fetched again once a week.
actor AutoEqIndex {
    static let shared = AutoEqIndex()

    static let base = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"
    /// How old the copy on disk may get before it is fetched again.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    private var entries: [AutoEqEntry]?
    private var loadedAt: Date?

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AutoEq", isDirectory: true)
            .appendingPathComponent("INDEX.md")
    }

    /// The headphones, from memory, disk or the network. A stale copy is refreshed, and kept when
    /// the refresh fails; with no copy at all a failure throws.
    func load(forceRefresh: Bool = false) async throws -> [AutoEqEntry] {
        if !forceRefresh, let entries, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.maxAge {
            return entries
        }
        let file = Self.file
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let age = (attributes?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) }
        if !forceRefresh, let age, age < Self.maxAge, let text = try? String(contentsOf: file, encoding: .utf8) {
            let parsed = Self.parse(text)
            if !parsed.isEmpty {
                remember(parsed)
                return parsed
            }
        }
        do {
            let started = ContinuousClock.now
            let (data, response) = try await BitChordHTTP.session.data(from: URL(string: Self.base + "INDEX.md")!)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8) else {
                throw URLError(.badServerResponse)
            }
            let parsed = Self.parse(text)
            guard !parsed.isEmpty else { throw URLError(.cannotParseResponse) }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            TrackLog.i("AutoEq", "index fetched: \(parsed.count) headphones, \(data.count / 1024) KB in \(TrackLog.ms(since: started))ms", about: nil)
            remember(parsed)
            return parsed
        } catch {
            TrackLog.w("AutoEq", "index fetch failed", error: error, about: nil)
            // A week-old list still finds the headphones; only no list at all is a failure.
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                let parsed = Self.parse(text)
                if !parsed.isEmpty {
                    remember(parsed)
                    return parsed
                }
            }
            throw error
        }
    }

    private func remember(_ parsed: [AutoEqEntry]) {
        entries = parsed
        loadedAt = Date()
    }

    /// `- [Name](./source/rig/Name) by source on rig`, one per line.
    static func parse(_ text: String) -> [AutoEqEntry] {
        var out: [AutoEqEntry] = []
        out.reserveCapacity(9_000)
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ["),
                  let nameEnd = line.range(of: "](./"),
                  let pathEnd = line.range(of: ") by ", options: .backwards),
                  nameEnd.upperBound <= pathEnd.lowerBound
            else { continue }
            let name = String(line[line.index(line.startIndex, offsetBy: 3)..<nameEnd.lowerBound])
            let encoded = String(line[nameEnd.upperBound..<pathEnd.lowerBound])
            guard !name.isEmpty, let path = encoded.removingPercentEncoding else { continue }
            let by = line[pathEnd.upperBound...]
            let source: String
            let rig: String?
            if let on = by.range(of: " on ") {
                source = String(by[..<on.lowerBound])
                rig = String(by[on.upperBound...])
            } else {
                source = String(by)
                rig = nil
            }
            out.append(AutoEqEntry(name: name, path: path, source: source, rig: rig, folded: fold(name)))
        }
        return out
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The entries whose name holds every word of `query`, names that start with it first, then
    /// the measurements AutoEq recommends. At most `limit`.
    static func search(_ query: String, in entries: [AutoEqEntry], limit: Int = 60) -> [AutoEqEntry] {
        let folded = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let words = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = entries.filter { entry in words.allSatisfy { entry.folded.contains($0) } }
        func rank(_ entry: AutoEqEntry) -> Int {
            if entry.folded.hasPrefix(folded) { return 0 }
            if entry.folded.contains(" " + words[0]) || entry.folded.contains("-" + words[0]) { return 1 }
            return 2
        }
        return Array(hits.sorted {
            (rank($0), $0.sourceRank, $0.name.count, $0.name) < (rank($1), $1.sourceRank, $1.name.count, $1.name)
        }.prefix(limit))
    }
}

/// A headphone's correction: its GraphicEQ curve, fetched and fitted to the seven bands.
enum AutoEqProfile {
    static func bands(for entry: AutoEqEntry) async throws -> [Float] {
        let folder = (entry.path as NSString).lastPathComponent
        let relative = "\(entry.path)/\(folder) GraphicEQ.txt"
        guard let encoded = relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: AutoEqIndex.base + encoded)
        else { throw URLError(.badURL) }
        let (data, response) = try await BitChordHTTP.session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        let points = parseGraphicEQ(text)
        guard points.count >= 8 else { throw URLError(.cannotParseResponse) }
        let bands = await Task.detached(priority: .userInitiated) { AutoEqFit.fit(points) }.value
        TrackLog.i("AutoEq", "\(entry.name) (\(entry.source)) → \(bands.map { String(format: "%.1f", $0) }.joined(separator: " "))", about: nil)
        return bands
    }

    /// The correction in a file the listener picked, fitted the same way, named as the file says or
    /// as it is called. Nil when there is none in it.
    static func correction(inFileAt url: URL) -> (name: String, bands: [Float])? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Asked before it is read: any file can be picked, a film included.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= HeadphoneCurveFile.maxBytes, let data = try? Data(contentsOf: url), let file = HeadphoneCurveFile(data) else { return nil }
        let name = file.name.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        return (name, AutoEqFit.fit(file.points.map { (hz: $0.hz, db: $0.db) }))
    }

    /// `GraphicEQ: 20 -9.9; 21 -10.0; …` as (Hz, dB) pairs.
    static func parseGraphicEQ(_ text: String) -> [(hz: Double, db: Double)] {
        guard let colon = text.firstIndex(of: ":") else { return [] }
        return text[text.index(after: colon)...].split(separator: ";").compactMap { pair in
            let parts = pair.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let hz = Double(parts[0]), let db = Double(parts[1]), hz > 0 else { return nil }
            return (hz: hz, db: db)
        }
    }
}

/// Fits AutoEq's correction curve with the equalizer's own seven filters (a low shelf, five bells
/// and a high shelf, as `EqualizerLayout` places them): a few Gauss-Newton steps on the summed
/// responses in decibels, plus a free overall level the equalizer's make-up gain takes care of.
enum AutoEqFit {
    static let sampleRate = 48_000.0

    static func fit(_ points: [(hz: Double, db: Double)]) -> [Float] {
        let slots = Array(EqualizerLayout.slots.prefix(EqualizerLayout.manualCount))
        let q = Double(EqualizerLayout.manualQ)
        let range = Double(EqualizerLayout.manualRangeDb)
        // 64 points from 25 Hz to 16 kHz, evenly spaced in octaves.
        let grid = (0..<64).map { 25 * pow(16_000.0 / 25, Double($0) / 63) }
        let target = grid.map { interpolate(points, at: $0) }
        // AutoEq's treble and deepest bass are the least certain parts of a measurement.
        let weights = grid.map { $0 > 10_000 || $0 < 30 ? 0.4 : 1.0 }
        let n = slots.count + 1
        var x = Array(repeating: 0.0, count: n)
        x[n - 1] = target.reduce(0, +) / Double(target.count)

        func response(_ slot: Int, _ gain: Double, _ hz: Double) -> Double {
            responseDb(kind: slots[slot].kind, centerHz: Double(slots[slot].frequencyHz), q: q, gainDb: gain, hz: hz)
        }

        for _ in 0..<8 {
            var jtj = Array(repeating: Array(repeating: 0.0, count: n), count: n)
            var jtr = Array(repeating: 0.0, count: n)
            for (index, hz) in grid.enumerated() {
                var model = x[n - 1]
                var row = Array(repeating: 0.0, count: n)
                for slot in 0..<slots.count {
                    model += response(slot, x[slot], hz)
                    row[slot] = (response(slot, x[slot] + 0.25, hz) - response(slot, x[slot] - 0.25, hz)) / 0.5
                }
                row[n - 1] = 1
                let residual = target[index] - model
                let w = weights[index]
                for i in 0..<n {
                    jtr[i] += w * row[i] * residual
                    for j in 0..<n { jtj[i][j] += w * row[i] * row[j] }
                }
            }
            // A little damping keeps neighbouring bands from fighting each other.
            for i in 0..<(n - 1) { jtj[i][i] += 0.05 }
            guard let step = solve(jtj, jtr) else { break }
            var moved = 0.0
            for i in 0..<n {
                let next = i < n - 1 ? min(max(x[i] + step[i], -range), range) : x[i] + step[i]
                moved = max(moved, abs(next - x[i]))
                x[i] = next
            }
            if moved < 0.05 { break }
        }
        // The sliders' own half-decibel steps.
        return x.prefix(slots.count).map { Float(($0 * 2).rounded() / 2) }
    }

    /// One filter's gain at `hz`, in decibels, for the bilinear-transformed shelf or bell the
    /// equalizer runs.
    static func responseDb(kind: EqualizerFilterKind, centerHz: Double, q: Double, gainDb: Double, hz: Double) -> Double {
        guard abs(gainDb) > 1e-6 else { return 0 }
        let a = pow(10, gainDb / 40)
        let nyquistSafe = min(hz, sampleRate * 0.49)
        let w = tan(.pi * nyquistSafe / sampleRate) / tan(.pi * min(centerHz, sampleRate * 0.49) / sampleRate)
        let s = a.squareRoot() / q
        // The analog prototype's numerator and denominator (s², s, 1 terms), as `EqualizerProcessor` runs them.
        let c: [Double]
        switch kind {
        case .bell: c = [1, a / q, 1, 1, 1 / (a * q), 1]
        case .lowShelf: c = [a, a * s, a * a, a, s, 1]
        case .highShelf: c = [a * a, a * s, a, 1, s, a]
        }
        let numerator = pow(c[2] - c[0] * w * w, 2) + pow(c[1] * w, 2)
        let denominator = pow(c[5] - c[3] * w * w, 2) + pow(c[4] * w, 2)
        guard denominator > 0, numerator > 0 else { return 0 }
        return 10 * log10(numerator / denominator)
    }

    /// The curve at `hz`, linear between its points on a log-frequency axis, flat past its ends.
    static func interpolate(_ points: [(hz: Double, db: Double)], at hz: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if hz <= first.hz { return first.db }
        if hz >= last.hz { return last.db }
        var low = 0
        var high = points.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if points[mid].hz <= hz { low = mid } else { high = mid }
        }
        let (p0, p1) = (points[low], points[high])
        let span = log(p1.hz) - log(p0.hz)
        guard span > 0 else { return p0.db }
        let t = (log(hz) - log(p0.hz)) / span
        return p0.db + (p1.db - p0.db) * t
    }

    /// Gaussian elimination with partial pivoting; nil for a singular system.
    static func solve(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
        let n = vector.count
        var a = matrix
        var b = vector
        for column in 0..<n {
            var pivot = column
            for row in (column + 1)..<n where abs(a[row][column]) > abs(a[pivot][column]) { pivot = row }
            guard abs(a[pivot][column]) > 1e-12 else { return nil }
            if pivot != column {
                a.swapAt(pivot, column)
                b.swapAt(pivot, column)
            }
            for row in (column + 1)..<n {
                let factor = a[row][column] / a[column][column]
                guard factor != 0 else { continue }
                for k in column..<n { a[row][k] -= factor * a[column][k] }
                b[row] -= factor * b[column]
            }
        }
        var x = Array(repeating: 0.0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            x[row] = sum / a[row][row]
        }
        return x
    }
}

/// The correction last applied, so the equalizer can name it while its bands are still in force.
enum AutoEqApplied {
    private static let nameKey = "autoeq_applied_name"
    private static let bandsKey = "autoeq_applied_bands"

    static func save(name: String, bands: [Float]) {
        UserDefaults.standard.set(name, forKey: nameKey)
        UserDefaults.standard.set(bands.map(Double.init), forKey: bandsKey)
    }

    /// The headphone's name, when `bands` are still the ones its correction set.
    static func name(matching bands: [Float]) -> String? {
        guard let name = UserDefaults.standard.string(forKey: nameKey),
              let saved = UserDefaults.standard.array(forKey: bandsKey) as? [Double],
              saved.count == bands.count,
              zip(saved, bands).allSatisfy({ abs($0 - Double($1)) < 0.01 })
        else { return nil }
        return name
    }
}

/// Equalizer → Headphone correction: search AutoEq's headphones and apply one.
struct AutoEqSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AutoEqEntry] = []
    @State private var query = ""
    @State private var loading = true
    @State private var failed = false
    @State private var applying: String?
    @State private var applyFailed: String?
    @State private var pickingFile = false
    @State private var fileFailed = false

    var body: some View {
        let results = AutoEqIndex.search(query, in: entries)
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty { fileSection }
                if loading && entries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.autoEqLoading).foregroundStyle(.secondary)
                    }
                } else if failed && entries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.autoEqFailed).foregroundStyle(.secondary)
                        Button(L10n.retry) { Task { await load(force: true) } }
                    }
                } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        Text(L10n.autoEqHint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } footer: {
                        Text(L10n.autoEqFooter)
                    }
                } else if results.isEmpty {
                    Text(L10n.autoEqNoResults(query)).foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(results) { entry in
                            Button { apply(entry) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "headphones")
                                        .foregroundStyle(.tint)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name).foregroundStyle(.primary)
                                        Text(applyFailed == entry.id ? L10n.autoEqApplyFailed : entry.measuredBy)
                                            .font(.footnote)
                                            .foregroundStyle(applyFailed == entry.id ? Color.red : .secondary)
                                    }
                                    Spacer(minLength: 8)
                                    if applying == entry.id { ProgressView() }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(applying != nil)
                        }
                    } footer: {
                        Text(L10n.autoEqFooter)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.autoEqSearchPrompt)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle(L10n.autoEqTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
            .boundedRefreshable { await load(force: true) }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.plainText, .json, .data]) { result in
                guard case .success(let url) = result else { return }
                apply(file: url)
            }
        }
        .task { await load(force: false) }
    }

    /// A correction the listener has as a file.
    private var fileSection: some View {
        Section {
            HStack(spacing: 12) {
                Button { pickingFile = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.badge.plus")
                            .foregroundStyle(.tint)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.autoEqFile).foregroundStyle(.primary)
                            Text(L10n.autoEqFileSubtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(applying != nil)
                .accessibilityIdentifier("autoEq.file")
                InfoButton(title: L10n.autoEqFile, summary: L10n.autoEqFileInfo, details: L10n.autoEqFileInfoMore, tip: L10n.autoEqFileInfoTip)
            }
        } footer: {
            if fileFailed { Text(L10n.autoEqFileFailed).foregroundStyle(.red) }
        }
    }

    private func apply(file url: URL) {
        fileFailed = false
        applying = url.absoluteString
        Task {
            let found = await Task.detached(priority: .userInitiated) { AutoEqProfile.correction(inFileAt: url) }.value
            applying = nil
            guard let found else {
                TrackLog.w("AutoEq", "no correction in the .\(url.pathExtension) file picked", about: nil)
                fileFailed = true
                return
            }
            TrackLog.i("AutoEq", "from a file → \(found.bands.map { String(format: "%.1f", $0) }.joined(separator: " "))", about: nil)
            use(found.bands, named: found.name)
        }
    }

    private func use(_ bands: [Float], named name: String) {
        settings.equalizerMode = .manual
        settings.equalizerBands = bands
        settings.equalizerEnabled = true
        AutoEqApplied.save(name: name, bands: bands)
        Haptics.shared.play(.select)
        applying = nil
        dismiss()
    }

    private func load(force: Bool) async {
        loading = true
        failed = false
        do {
            entries = try await AutoEqIndex.shared.load(forceRefresh: force)
        } catch {
            failed = true
        }
        loading = false
    }

    private func apply(_ entry: AutoEqEntry) {
        applying = entry.id
        applyFailed = nil
        Task {
            do {
                let bands = try await AutoEqProfile.bands(for: entry)
                use(bands, named: entry.name)
            } catch {
                TrackLog.w("AutoEq", "\(entry.name) failed", error: error, about: nil)
                applying = nil
                applyFailed = entry.id
            }
        }
    }
}
