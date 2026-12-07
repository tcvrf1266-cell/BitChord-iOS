import BitChordCore
import Foundation
import InnerTube
import SwiftUI
import Theming

// Ports Android's Song Info (1.8.1, credits in 1.10): shared/data/SongInfoRepository.kt (the watch
// page's counts, the release, YouTube Music's credits) and ui/components/SongInfoDialog.kt.

struct SongCredit: Hashable, Sendable {
    let role: String
    let names: [String]

    var text: String { names.joined(separator: ", ") }
}

struct SongInfo: Hashable, Sendable {
    var album: String?
    var releaseYear: String?
    var releaseDate: String?
    var views: String?
    var likes: String?
    var comments: String?
    var credits: [SongCredit] = []
    var failed = false
}

enum SongInfoFormat {
    /// YouTube's short form of a raw count: 950 → "950", 1234 → "1.2K", 2345678 → "2.3M".
    /// Truncated rather than rounded, as YouTube does. Text that isn't a plain number is returned as is.
    static func compactCount(_ raw: String) -> String {
        guard let n = Int64(raw), n >= 0 else { return raw }
        let unit: Int64
        let suffix: String
        if n >= 1_000_000_000 { (unit, suffix) = (1_000_000_000, "B") }
        else if n >= 1_000_000 { (unit, suffix) = (1_000_000, "M") }
        else if n >= 1_000 { (unit, suffix) = (1_000, "K") }
        else { return String(n) }
        let whole = n / unit
        if whole >= 10 { return "\(whole)\(suffix)" }
        let tenth = n % unit * 10 / unit
        let separator = Locale.current.decimalSeparator ?? "."
        return tenth == 0 ? "\(whole)\(suffix)" : "\(whole)\(separator)\(tenth)\(suffix)"
    }
}

/// Loaded only when asked for. Counts belong to this exact upload, never a search match.
enum SongInfoRepository {
    static func load(_ song: Song, repository: YTMusicRepository, client: InnerTubeClient) async -> SongInfo {
        if song.localUri != nil || !BestPart.isYouTubeId(song.videoId) {
            return SongInfo(album: song.albumName)
        }
        async let statistics = attempt { try await watchPage(song.videoId) }
        async let credits = attempt { try await fetchCredits(song.videoId, client: client) }

        var album = song.albumName
        var year: String?
        var releaseFailed = false
        do {
            var albumId = song.albumId
            if albumId == nil || albumId?.isEmpty == true {
                let linked = try await repository.trackLinks(videoId: song.videoId)
                if album == nil { album = linked.albumName }
                albumId = linked.albumId
            }
            if let albumId, !albumId.isEmpty {
                let header = try await repository.browseSongs(browseId: albumId).header
                if album == nil { album = header?.title }
                year = header?.subtitle
                    .split(separator: "•")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { $0.range(of: #"^(?:19|20)[0-9]{2}$"#, options: .regularExpression) != nil }
            }
        } catch {
            releaseFailed = true
        }

        let stat = await statistics
        let ytmCredits = (await credits) ?? []
        var info = stat ?? SongInfo(failed: true)
        info.album = album
        info.releaseYear = year
        info.credits = ytmCredits.isEmpty ? (stat?.credits ?? []) : ytmCredits
        info.failed = info.failed || releaseFailed
        return info
    }

    private static func attempt<T>(_ block: () async throws -> T) async -> T? {
        try? await block()
    }

    // MARK: The watch page

    private static func watchPage(_ videoId: String) async throws -> SongInfo {
        var components = URLComponents(string: "https://www.youtube.com/watch")!
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        components.queryItems = [URLQueryItem(name: "v", value: videoId), URLQueryItem(name: "hl", value: language)]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        // Without a consent answer an EU request is redirected to consent.youtube.com, whose page
        // has no player response. SOCS=CAI is "reject all": it answers and opts into nothing.
        request.setValue("SOCS=CAI", forHTTPHeaderField: "Cookie")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let html = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        return try SongInfoParser.parse(html, videoId: videoId)
    }

    // MARK: Credits

    private static func fetchCredits(_ videoId: String, client: InnerTubeClient) async throws -> [SongCredit] {
        // The credits browse directly: reliable for catalogue tracks on YouTube Music.
        if let page = try? await client.browse("MPTC" + videoId), let root = foundation(page) {
            let direct = parseCreditsPage(root)
            if !direct.isEmpty { return direct }
        }
        guard let next = foundation(try await client.next(videoId: videoId)),
              let endpoint = findCreditsEndpoint(next, videoId: videoId),
              let browseId = endpoint["browseId"] as? String else { return [] }
        let params = endpoint["params"] as? String
        guard let page = foundation(try await client.browse(browseId, params: params)) else { return [] }
        return parseCreditsPage(page)
    }

    private static func foundation(_ json: InnerTubeJSON) -> Any? {
        try? JSONSerialization.jsonObject(with: json.serialized())
    }

    /// The credits browse endpoint in a `next` answer: one whose page type marks it as credits,
    /// else any menu row whose text says credits.
    static func findCreditsEndpoint(_ root: Any, videoId: String) -> [String: Any]? {
        func pageType(_ browse: [String: Any]) -> String {
            let configs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any]
            let music = configs?["browseEndpointContextMusicConfig"] as? [String: Any]
            return music?["pageType"] as? String ?? ""
        }
        func isCreditsBrowse(_ browse: [String: Any]) -> Bool {
            let id = browse["browseId"] as? String ?? ""
            return pageType(browse).contains("CREDIT") || id.hasPrefix("MPTC")
        }
        func browse(of nav: [String: Any]) -> [String: Any]? {
            (nav["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
        }

        let allRows = SongInfoJSON.objects(named: "playlistPanelVideoRenderer", in: root)
        let mine = allRows.filter { $0["videoId"] as? String == videoId }
        var scopes: [Any] = mine.isEmpty ? allRows : mine
        scopes.append(root)
        for scope in scopes {
            let items = SongInfoJSON.objects(named: "menuNavigationItemRenderer", in: scope)
            if let endpoint = items.lazy.compactMap({ browse(of: $0) }).first(where: isCreditsBrowse) { return endpoint }
            if let endpoint = items.lazy.compactMap({ nav -> [String: Any]? in
                guard let b = browse(of: nav), SongInfoJSON.runsText(nav).localizedCaseInsensitiveContains("credit") else { return nil }
                return b
            }).first { return endpoint }
        }
        return SongInfoJSON.objects(named: "browseEndpoint", in: root).first(where: isCreditsBrowse)
    }

    static func parseCreditsPage(_ root: Any) -> [SongCredit] {
        var credits: [SongCredit] = []
        // The song credits browse page (MPTC…).
        for section in SongInfoJSON.objects(named: "dismissableDialogContentSectionRenderer", in: root) {
            let role = SongInfoJSON.runsText(section["title"]).trimmingCharacters(in: .whitespaces)
            let names = splitNames([SongInfoJSON.runsText(section["subtitle"])])
            if !role.isEmpty, !names.isEmpty { credits.append(SongCredit(role: role, names: names)) }
        }
        if !credits.isEmpty { return distinct(credits) }
        // Responsive rows: flex column 0 is the role, the rest the names.
        for item in SongInfoJSON.objects(named: "musicResponsiveListItemRenderer", in: root) {
            let flex = item["flexColumns"] as? [Any] ?? []
            let role = flex.first.map { rendererText($0) }?.trimmingCharacters(in: .whitespaces) ?? ""
            let names = flex.count > 1
                ? flex.dropFirst().flatMap { splitNames([rendererText($0)]) }
                : splitNames([SongInfoJSON.runsText(item["subtitle"])])
            if !role.isEmpty, !names.isEmpty { credits.append(SongCredit(role: role, names: names)) }
        }
        if !credits.isEmpty { return distinct(credits) }
        // Shelf-based layouts.
        let shelves = SongInfoJSON.objects(named: "musicShelfRenderer", in: root) + SongInfoJSON.objects(named: "musicCarouselShelfRenderer", in: root)
        for shelf in shelves {
            let role = SongInfoJSON.runsText(shelf["header"]).trimmingCharacters(in: .whitespaces)
            let contents = shelf["contents"] as? [Any] ?? []
            let names = contents.flatMap { splitNames([SongInfoJSON.runsText($0)]) }
            if !role.isEmpty, !names.isEmpty { credits.append(SongCredit(role: role, names: names)) }
        }
        return distinct(credits)
    }

    private static func rendererText(_ element: Any) -> String {
        SongInfoJSON.objects(named: "text", in: element).lazy.map { SongInfoJSON.runsText($0) }.first { !$0.isEmpty }
            ?? SongInfoJSON.runsText(element)
    }

    private static func splitNames(_ strings: [String]) -> [String] {
        let joined = strings.joined()
        guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let pattern = #"\r?\n+|\s*[•·]\s*|\s*,\s+(?=[\p{Lu}"'])"#
        let parts = SongInfoJSON.split(joined, pattern: pattern)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ",•·")) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return parts.isEmpty ? [joined.trimmingCharacters(in: .whitespacesAndNewlines)] : parts
    }

    static func distinct(_ credits: [SongCredit]) -> [SongCredit] {
        var seen = Set<String>()
        return credits.filter { seen.insert($0.role.lowercased() + "\u{1}" + $0.text.lowercased()).inserted }
    }
}

/// The watch page's own metadata: `ytInitialPlayerResponse` and `ytInitialData`.
enum SongInfoParser {
    static func parse(_ html: String, videoId: String) throws -> SongInfo {
        guard let player = extract(html, name: "ytInitialPlayerResponse") else { throw URLError(.cannotParseResponse) }
        let details = player["videoDetails"] as? [String: Any] ?? [:]
        guard details["videoId"] as? String == videoId else { throw URLError(.cannotParseResponse) }
        let data = extract(html, name: "ytInitialData")
        // Only the current video's primary renderer: recommendations also carry counts.
        let primary = data.flatMap { SongInfoJSON.objects(named: "videoPrimaryInfoRenderer", in: $0).first }
        let oldLike = primary.flatMap { p in
            SongInfoJSON.objects(named: "toggleButtonRenderer", in: p)
                .first { ($0["defaultIcon"] as? [String: Any])?["iconType"] as? String == "LIKE" }
                .flatMap { text($0["defaultText"]) }
        }
        let newLike = primary.flatMap { p in
            SongInfoJSON.objects(named: "likeButtonViewModel", in: p).first
                .flatMap { SongInfoJSON.objects(named: "buttonViewModel", in: $0).first }
                .flatMap { $0["title"] as? String }
        }
        var comments: String?
        if let data {
            comments = SongInfoJSON.objects(named: "commentsHeaderRenderer", in: data)
                .lazy.compactMap { withCount(text($0["countText"])) }.first
            if comments == nil {
                comments = SongInfoJSON.objects(named: "commentsEntryPointHeaderRenderer", in: data).first
                    .flatMap { withCount(text($0["commentCount"])) }
            }
            if comments == nil {
                comments = SongInfoJSON.objects(named: "engagementPanelSectionListRenderer", in: data)
                    .first {
                        $0["targetId"] as? String == "engagement-panel-comments-section"
                            || $0["panelIdentifier"] as? String == "engagement-panel-comments-section"
                    }
                    .flatMap { SongInfoJSON.objects(named: "engagementPanelTitleHeaderRenderer", in: $0).first }
                    .flatMap { withCount(text($0["contextualInfo"])) }
            }
        }
        let views = (details["viewCount"] as? String).flatMap { raw in (Int64(raw) ?? -1) >= 0 ? raw : nil }
        return SongInfo(
            releaseDate: releaseDate(details["shortDescription"] as? String),
            views: views,
            likes: withCount(newLike ?? oldLike),
            comments: comments,
            credits: musicSectionCredits(data),
            failed: data == nil
        )
    }

    private static func musicSectionCredits(_ data: [String: Any]?) -> [SongCredit] {
        guard let data else { return [] }
        var credits: [SongCredit] = []
        for section in SongInfoJSON.objects(named: "videoDescriptionMusicSectionRenderer", in: data) {
            let rows = SongInfoJSON.objects(named: "infoRowRenderer", in: section)
                + SongInfoJSON.objects(named: "metadataRowRenderer", in: section)
                + SongInfoJSON.objects(named: "premiumMetadataRowRenderer", in: section)
            for row in rows {
                guard let role = text(row["title"]) else { continue }
                let values = [text(row["defaultMetadata"]), text(row["expandedMetadata"]), text(row["contents"]), text(row["content"])]
                    .compactMap { $0 }.joined()
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                var names = SongInfoJSON.split(values, pattern: #"\s*[•·]\s*|\s*,\s*(?=[A-Z])"#)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if names.isEmpty, !values.isEmpty { names = [values] }
                if !role.isEmpty, !names.isEmpty { credits.append(SongCredit(role: role, names: names)) }
            }
            if credits.isEmpty {
                for lockup in SongInfoJSON.objects(named: "carouselLockupRenderer", in: section) {
                    for row in SongInfoJSON.objects(named: "infoRowRenderer", in: lockup) {
                        guard let role = text(row["title"]) else { continue }
                        let values = [text(row["defaultMetadata"]), text(row["expandedMetadata"])].compactMap { $0 }.joined()
                            .trimmingCharacters(in: .whitespaces)
                        if !role.isEmpty, !values.isEmpty { credits.append(SongCredit(role: role, names: [values])) }
                    }
                }
            }
        }
        return SongInfoRepository.distinct(credits)
    }

    /// Catalogue uploads state "Released on: yyyy-MM-dd" in their description. Upload dates describe
    /// the video and never stand in for a recording's release.
    private static func releaseDate(_ description: String?) -> String? {
        guard let description else { return nil }
        for line in description.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: #"^Released on:\s*(\d{4}-\d{2}-\d{2})$"#, options: [.regularExpression, .caseInsensitive]) else { continue }
            let date = String(trimmed[range].suffix(10))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: date) != nil ? date : nil
        }
        return nil
    }

    /// Balanced JSON extraction tolerates braces inside titles and trailing script statements.
    static func extract(_ html: String, name: String) -> [String: Any]? {
        guard let regex = try? NSRegularExpression(pattern: "(?:var\\s+)?\(name)\\s*=\\s*") else { return nil }
        let utf16 = Array(html.utf16)
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let start = match.range.location + match.range.length
            guard start < utf16.count, utf16[start] == 0x7B else { continue } // "{"
            var depth = 0
            var quoted = false
            var escaped = false
            var index = start
            while index < utf16.count {
                let c = utf16[index]
                if quoted {
                    if escaped { escaped = false } else if c == 0x5C { escaped = true } else if c == 0x22 { quoted = false }
                } else if c == 0x22 {
                    quoted = true
                } else if c == 0x7B {
                    depth += 1
                } else if c == 0x7D {
                    depth -= 1
                    if depth == 0 {
                        let slice = ns.substring(with: NSRange(location: start, length: index - start + 1))
                        if let data = slice.data(using: .utf8),
                           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            return object
                        }
                        break
                    }
                }
                index += 1
            }
        }
        return nil
    }

    private static func withCount(_ text: String?) -> String? {
        guard let text, text.contains(where: \.isNumber) else { return nil }
        return text
    }

    private static func text(_ element: Any?) -> String? {
        guard let object = element as? [String: Any] else { return nil }
        let value = (object["simpleText"] as? String)
            ?? (object["runs"] as? [Any]).map { $0.compactMap { ($0 as? [String: Any])?["text"] as? String }.joined() }
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

/// Walking YouTube's JSON as Foundation objects.
enum SongInfoJSON {
    /// Every object stored under `name`, anywhere under `root`, outermost first.
    static func objects(named name: String, in root: Any) -> [[String: Any]] {
        var found: [[String: Any]] = []
        func walk(_ element: Any) {
            if let object = element as? [String: Any] {
                for (key, value) in object {
                    if key == name, let match = value as? [String: Any] { found.append(match) }
                    walk(value)
                }
            } else if let array = element as? [Any] {
                array.forEach(walk)
            }
        }
        walk(root)
        return found
    }

    /// `simpleText`, the joined `runs`, or a nested `text`.
    static func runsText(_ element: Any?) -> String {
        guard let element else { return "" }
        if let text = element as? String { return text }
        if let array = element as? [Any] { return array.map { runsText($0) }.joined() }
        guard let object = element as? [String: Any] else { return "" }
        if let simple = object["simpleText"] as? String { return simple }
        if let runs = object["runs"] as? [Any] {
            return runs.compactMap { ($0 as? [String: Any])?["text"] as? String }.joined()
        }
        if let text = object["text"] { return runsText(text) }
        return ""
    }

    static func split(_ text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [text] }
        let ns = text as NSString
        var parts: [String] = []
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: last, length: match.range.location - last)))
            last = match.range.location + match.range.length
        }
        parts.append(ns.substring(from: last))
        return parts
    }
}

// MARK: - The panel

/// The song menu's Song Info page: album, release, the upload's counts, then the credits.
struct SongInfoPanel: View {
    let song: Song
    let palette: ArtworkPalette
    let onBack: () -> Void

    @Environment(AppModel.self) private var model
    @State private var info: SongInfo?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetPanelHeader(title: L10n.songInfo, subtitle: song.artist.isEmpty ? song.title : "\(song.title) · \(song.artist)", onBack: onBack)
            SheetDivider(color: palette.dividerColor)
            row(L10n.songInfoAlbum, info?.album ?? song.albumName)
            row(L10n.songInfoReleaseDate, info?.releaseDate ?? info?.releaseYear)
            row(L10n.songInfoViews, info?.views.map(SongInfoFormat.compactCount))
            row(L10n.songInfoLikes, info?.likes)
            row(L10n.songInfoComments, info?.comments)
            if let credits = info?.credits, !credits.isEmpty {
                ForEach(Array(credits.enumerated()), id: \.offset) { _, credit in
                    SheetDivider(color: palette.dividerColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(credit.role)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(credit.text)
                            .font(CollectionsType.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
            if info?.failed == true {
                Text(L10n.songInfoError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                SheetActionRow(symbol: "arrow.clockwise", label: L10n.songInfoRetry, accent: palette.accentColor, identifier: "songInfo.retry") {
                    info = nil
                    attempt += 1
                }
            }
        }
        .task(id: "\(song.videoId)#\(attempt)") {
            info = nil
            info = await SongInfoRepository.load(song, repository: model.repository, client: model.innerTube)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songInfo")
    }

    /// Label on the left, value on the right; a small spinner stands in while it loads.
    private func row(_ label: String, _ value: String?) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(CollectionsType.body)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            if let value {
                Text(value)
                    .font(CollectionsType.body)
                    .multilineTextAlignment(.trailing)
            } else if info == nil {
                ProgressView().controlSize(.small)
            } else {
                Text(L10n.songInfoUnavailable)
                    .font(CollectionsType.body)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}
