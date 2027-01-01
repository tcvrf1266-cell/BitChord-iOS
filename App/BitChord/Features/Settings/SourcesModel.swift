import BitChordCore
import Foundation
import Observation
import Sources

// The state and rules of ui/screens/SourcesScreen.kt and its editors (SourceEditorAlert,
// ServerEditorHost as MainActivity.kt configured it for WebDAV and SMB), apart from the views.

/// The Sources screen's list: the order sources are tried in, their switches, and what each row's
/// second line says.
@MainActor
@Observable
final class SourcesModel {
    let registry: SourceRegistry
    /// Last known reachability per source, filled in as the probes come back.
    private(set) var health: [String: SourceHealth] = [:]
    /// The qualities each addon lets the listener choose between, as its manifest last said.
    private(set) var qualityOptions: [String: [AddonQualityOption]] = [:]

    /// How each addon has been answering, as last read (``readActivity()``).
    private(set) var activity: [String: AddonActivity] = [:]

    init(registry: SourceRegistry) {
        self.registry = registry
    }

    /// Addons first, in the user's drag order: they are the only rows whose order is theirs.
    var addons: [SourceConfig] { registry.configs.filter { $0.kind.isUserAdded } }

    /// Everything else, ranked by kind, which is fixed and not something a drag should argue with.
    var fixed: [SourceConfig] {
        registry.configs.filter { !$0.kind.isUserAdded }.sorted { $0.kind.rank < $1.kind.rank }
    }

    /// Probes every server-backed source so an addon gets a reachability line (the only feedback
    /// that a pasted URL was any good) and takes its manifest's own name.
    func refreshHealth() async {
        let results = await registry.refreshHealth()
        health.merge(results) { _, new in new }
        for config in registry.configs where config.kind == .addon {
            guard let addon = registry.instance(config.id) as? AddonSource, let options = await addon.qualityOptions() else { continue }
            qualityOptions[config.id] = options
        }
        readActivity()
    }

    /// Asks the addons that keep a daily count what is left of it. Costs none of it.
    func refreshAllowances() async {
        for config in registry.configs where config.kind == .addon && config.enabled {
            await (registry.instance(config.id) as? AddonSource)?.refreshAllowance()
        }
        readActivity()
    }

    /// Takes what the addons are already known to be doing: no request, so the screen can keep up
    /// with a limit reached or lifted while it is open.
    func readActivity() {
        var now: [String: AddonActivity] = [:]
        for config in registry.configs where config.kind == .addon {
            now[config.id] = (registry.instance(config.id) as? AddonSource)?.activity
        }
        if now != activity { activity = now }
    }

    /// What an addon's state line says; nil for a source without one, and for an addon that is off
    /// or not set up, whose row already says so.
    func addonState(_ config: SourceConfig) -> AddonState? {
        guard config.kind == .addon, config.enabled, config.isComplete else { return nil }
        return AddonState(health: health[config.id], activity: activity[config.id] ?? AddonActivity())
    }

    /// What the quality line of an addon's row says: the listener's pick by the addon's own name
    /// for it, or Automatic. Nil for a source with no choice to offer. A pick the addon no longer
    /// lists isn't sent (``SourceConfig/pickedQuality``), so it reads as Automatic.
    func qualityLabel(_ config: SourceConfig) -> String? {
        guard let options = qualityOptions[config.id], !options.isEmpty else { return nil }
        return options.first { $0.value == config.pickedQuality }?.label ?? L10n.addonQualityAutomatic
    }

    func pickQuality(_ value: String?, for config: SourceConfig) {
        registry.setPickedQuality(config.id, value)
    }

    /// The ceiling in force right now: the only one this screen can speak for.
    static func ceiling(settings: AppSettings, metered: Bool?) -> AudioQuality {
        metered == true ? settings.audioQualityCellular : settings.audioQualityWifi
    }

    /// Switched on, but not reached on this connection. Said on the row rather than by moving the
    /// switch, so the switch keeps meaning "I want this source".
    static func skippedByQuality(_ config: SourceConfig, ceiling: AudioQuality) -> Bool {
        config.enabled && !ceiling.permits(config.kind)
    }

    /// The group's footer: the order rule, then what caps lossless today if anything does.
    func footer(ceiling: AudioQuality) -> String {
        var text = L10n.sourcesOrderFooter
        if !addons.isEmpty { text += "\n\n" + L10n.sourcesEditHint }
        let anyLosslessSource = registry.configs.contains { $0.enabled && $0.isComplete && $0.kind.canServeLossless }
        if ceiling == .medium || ceiling == .low {
            text += "\n\n" + L10n.sourcesQualityCapped
        } else if ceiling == .lossless, !anyLosslessSource {
            text += "\n\n" + L10n.sourcesNoLossless
        }
        return text
    }

    /// The second line of a row: what the source is, or what is wrong with it. The ceiling outranks
    /// the health line — a source that won't be asked isn't described by whether it answered.
    func statusLine(_ config: SourceConfig, ceiling: AudioQuality, metered: Bool) -> String {
        if Self.skippedByQuality(config, ceiling: ceiling) {
            return L10n.sourceSkippedByQuality(metered ? L10n.mobileData : L10n.wifi, ceiling.settingsLabel)
        }
        // At its limit the addon's manifest can go unanswered too: the state line says what is wrong.
        let known: SourceHealth? = activity[config.id]?.atLimit == true && !isRejected(config) ? .ok(detail: nil) : health[config.id]
        let status = Self.statusLine(config, health: known)
        if let first = Self.accountAhead(of: config, in: addons) {
            return L10n.sourceSpareAccount(first.displayName) + " · " + status
        }
        return status
    }

    /// The account on the same addon server that takes its turn before `config` (see
    /// ``SourceRegistry/accountGroup(_:)``), or nil when `config` is the first or stands alone.
    static func accountAhead(of config: SourceConfig, in addons: [SourceConfig]) -> SourceConfig? {
        guard config.kind == .addon, config.enabled, let group = SourceRegistry.accountGroup(config.baseUrl) else { return nil }
        let first = addons.first { $0.kind == .addon && $0.enabled && $0.isComplete && SourceRegistry.accountGroup($0.baseUrl) == group }
        return first.flatMap { $0.id == config.id ? nil : $0 }
    }

    static func statusLine(_ config: SourceConfig, health: SourceHealth?) -> String {
        let labels = config.kind.labels.prefix(3).map(localizedLabel).joined(separator: " · ")
        if !config.isComplete { return L10n.sourceSetupRequired }
        if config.kind == .jioSaavn { return L10n.jiosaavnMismatchWarning }
        switch health {
        case .ok(let detail): return ([detail].compactMap { $0 } + [labels]).joined(separator: " · ")
        case .rejected(let reason): return reason
        case .unreachable(let reason): return L10n.sourceUnreachable(reason)
        case nil: return config.kind.needsServer ? L10n.checking : labels
        }
    }

    /// BitChordKit names what a source offers in English; the formats ("FLAC", "320kbps") read the
    /// same everywhere.
    private static func localizedLabel(_ label: String) -> String {
        switch label {
        case "Lossy": return L10n.sourceLabelLossy
        case "Full catalogue": return L10n.sourceLabelFullCatalogue
        case "High Quality": return L10n.sourceLabelHighQuality
        default: return label
        }
    }

    /// Only a rejection is coloured: a server that is merely down will be up again on its own.
    func isRejected(_ config: SourceConfig) -> Bool {
        if case .rejected = health[config.id] { return true }
        return false
    }

    /// YouTube gets no switch at all: it can't be switched off.
    static func hasSwitch(_ config: SourceConfig) -> Bool { config.kind != .youtube }

    /// Anything the user configured is theirs to edit; JioSaavn and YouTube have no address.
    static func isEditable(_ config: SourceConfig) -> Bool { config.kind.needsServer }

    /// Flips a source. Returns true instead when turning JioSaavn on needs the mismatch warning
    /// confirmed first (then call ``confirmJioSaavn()``).
    func setEnabled(_ config: SourceConfig, _ on: Bool) -> Bool {
        if config.kind == .jioSaavn && on && !config.enabled { return true }
        registry.setEnabled(config.id, on)
        return false
    }

    /// Takes an addon away for good, and with it its place in the profile shared between devices.
    func remove(_ config: SourceConfig) {
        registry.remove(config.id)
        readActivity()
    }

    func confirmJioSaavn() {
        if let jioSaavn = registry.configs.first(where: { $0.kind == .jioSaavn }) {
            registry.setEnabled(jioSaavn.id, true)
        }
    }

    /// A drag within the addons.
    func moveAddons(from source: IndexSet, to destination: Int) {
        var ids = addons.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        registry.reorderAddons(ids)
    }
}

/// What an addon is doing right now, in the words of its row's state line.
struct AddonState: Equatable {
    enum Kind: Equatable {
        case checking, working, refused
        /// Until when, as far as anyone knows.
        case atLimit(Date?)
        case down(Date?)
        /// Songs are found, but the files they lead to don't open, or some of them don't.
        case filesRefused, someFilesRefused
    }
    let kind: Kind
    let allowance: AddonAllowance?

    init(health: SourceHealth?, activity: AddonActivity) {
        allowance = activity.allowance
        // What it answered to the last real request outranks the manifest, which goes on answering
        // while every search is refused.
        if case .rejected = health {
            kind = .refused
        } else if activity.atLimit {
            kind = .atLimit(activity.limitEnds)
        } else if let until = activity.downUntil {
            kind = .down(until)
        } else if activity.files != .open {
            kind = activity.files == .allRefused ? .filesRefused : .someFilesRefused
        } else {
            switch health {
            case .unreachable: kind = .down(nil)
            case nil: kind = .checking
            default: kind = .working
            }
        }
    }

    /// "Attivo · 61 richieste rimaste oggi su 100", "Limite di richieste raggiunto · riprova alle 01:00".
    @MainActor
    var text: String {
        var parts: [String]
        switch kind {
        case .checking: return L10n.checking
        case .refused: return L10n.addonStateRefused
        case .working: parts = [L10n.addonStateActive]
        case .atLimit(let until): parts = [L10n.addonStateLimited] + (until.map { [L10n.addonStateRetry(Self.time($0))] } ?? [])
        case .filesRefused: parts = [L10n.addonStateFilesRefused]
        case .someFilesRefused: parts = [L10n.addonStateSomeFilesRefused]
        case .down(let until): parts = [L10n.addonStateDown] + (until.map { [L10n.addonStateRetry(Self.time($0))] } ?? [])
        }
        if let allowance, kind == .working || activeButRefused || allowance.isSpent {
            parts.append(L10n.addonStateLeft(Self.count(allowance.remainingToday), Self.count(allowance.dailyLimit)))
        }
        return parts.joined(separator: " · ")
    }

    /// It takes requests, whatever becomes of the files.
    private var activeButRefused: Bool { kind == .filesRefused || kind == .someFilesRefused }

    /// Whole requests: a quarter of one left can't be spent on much.
    static func count(_ value: Double) -> String {
        value.rounded(.down).formatted(.number.precision(.fractionLength(0)).locale(LanguageBundle.locale))
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().locale(LanguageBundle.locale))
    }
}

/// Add or edit a source that has an address (SourcesScreen.kt `SourceEditorAlert`).
///
/// Test is offered rather than required: a server that happens to be asleep is still worth saving.
/// Both buttons identify what is at the URL, refuse a duplicate and probe it; Save then stores a
/// success even when the probe was unhappy, but never a URL nothing can be made of.
@MainActor
@Observable
final class AddonEditorModel {
    let registry: SourceRegistry
    let original: SourceConfig
    let isNew: Bool
    /// Changing the address clears the result: it described the address it was run against.
    var url: String { didSet { if url != oldValue { status = nil } } }
    private(set) var busy = false
    private(set) var status: String?
    private(set) var statusIsGood = false

    init(registry: SourceRegistry, config: SourceConfig) {
        self.registry = registry
        original = config
        isNew = registry.config(config.id) == nil
        url = config.baseUrl
    }

    var title: String { isNew ? L10n.addAddon : original.displayName }
    var canSubmit: Bool { !url.trimmingCharacters(in: .whitespaces).isEmpty && !busy }

    /// Runs the check; returns true when the source was stored.
    @discardableResult
    func run(save: Bool) async -> Bool {
        busy = true
        status = nil
        defer { busy = false }
        let editing = isNew ? nil : original
        let found: SourceConfig
        do {
            found = try await registry.identify(url.trimmingCharacters(in: .whitespacesAndNewlines), editing: editing)
        } catch {
            statusIsGood = false
            let message = error.localizedDescription
            status = message.isEmpty ? L10n.sourceUnrecognised : message
            return false
        }
        // Checked against the identified base rather than the typed text, so an addon's root and
        // its manifest.json are recognised as the one source they are.
        if let existing = registry.duplicateOf(found.baseUrl, exceptId: editing?.id) {
            statusIsGood = false
            status = L10n.sourceAlreadyAdded(existing.displayName)
            return false
        }
        let health = await registry.probeCandidate(found)
        statusIsGood = health.isOk
        switch health {
        case .ok(let detail): status = ([L10n.connected, found.kind.label] + [detail].compactMap { $0 }).joined(separator: " · ")
        case .rejected(let reason), .unreachable(let reason): status = reason
        }
        guard save else { return false }
        if isNew { registry.add(found) } else { registry.update(found) }
        return true
    }

    func remove() {
        registry.remove(original.id)
    }
}

/// One personal library behind a server: WebDAV or SMB.
@MainActor
enum RemoteLibraryKind: String, Identifiable {
    case webDAV, smb
    nonisolated var id: String { rawValue }

    var title: String { self == .webDAV ? L10n.webdav : L10n.smb }
    var description: String { self == .webDAV ? L10n.webdavDescription : L10n.smbDescription }
    var symbol: String { self == .webDAV ? "cloud" : "externaldrive.connected.to.line.below" }
    var listSubtitle: String { self == .webDAV ? L10n.webdavSubtitle : L10n.smbSubtitle }
    var disconnectTitle: String { self == .webDAV ? L10n.webdavDisconnect : L10n.smbDisconnect }

    func testFailed(_ reason: String) -> String {
        self == .webDAV ? L10n.webdavTestFailed(reason) : L10n.smbTestFailed(reason)
    }

    func isConfigured(_ settings: AppSettings) -> Bool {
        self == .webDAV ? settings.isWebDAVConfigured : settings.isSMBConfigured
    }

    /// "server · user", "host · share · user", or "not set up".
    func summary(_ settings: AppSettings) -> String {
        switch self {
        case .webDAV:
            if settings.webdavUrl.isEmpty { return L10n.webdavNotConfigured }
            return settings.webdavUsername.isEmpty ? settings.webdavUrl : "\(settings.webdavUrl) · \(settings.webdavUsername)"
        case .smb:
            if !settings.isSMBConfigured { return L10n.smbNotConfigured }
            let base = "\(settings.smbHost) · \(settings.smbShare)"
            return settings.smbUsername.isEmpty ? base : "\(base) · \(settings.smbUsername)"
        }
    }

    /// The editor's fields, opening on the saved values.
    func fields(_ settings: AppSettings) -> [ServerField] {
        switch self {
        case .webDAV:
            return [
                ServerField(placeholder: L10n.webdavServerUrlHint, value: settings.webdavUrl, kind: .url),
                ServerField(placeholder: L10n.username, value: settings.webdavUsername),
                ServerField(placeholder: L10n.password, value: settings.webdavPassword, kind: .password),
            ]
        case .smb:
            return [
                ServerField(placeholder: L10n.smbServerHint, value: settings.smbHost, kind: .url),
                ServerField(placeholder: L10n.smbShareHint, value: settings.smbShare),
                ServerField(placeholder: L10n.smbFolderHint, value: settings.smbBasePath),
                ServerField(placeholder: L10n.username, value: settings.smbUsername),
                ServerField(placeholder: L10n.password, value: settings.smbPassword, kind: .password),
            ]
        }
    }

    /// WebDAV needs its URL; SMB its host and share.
    func canSubmit(_ values: [String]) -> Bool {
        let filled = values.map { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return self == .webDAV ? filled.first == true : filled.count >= 2 && filled[0] && filled[1]
    }

    /// Stores the fields, trimmed (passwords as typed).
    func save(_ values: [String], to settings: AppSettings) {
        let v = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        switch self {
        case .webDAV:
            settings.configureWebDAV(url: v[0], username: v[1], password: values[2])
        case .smb:
            settings.configureSMB(host: v[0], share: v[1], basePath: v[2], username: v[3], password: values[4])
        }
    }

    func disconnect(_ settings: AppSettings) {
        self == .webDAV ? settings.clearWebDAV() : settings.clearSMB()
    }
}

/// One field of a server editor.
struct ServerField: Hashable {
    enum Kind { case text, url, password }
    let placeholder: String
    var value: String
    var kind: Kind = .text
}

/// Runs a connection test against the values in an editor or the saved ones. Injected so tests
/// don't need a server.
typealias RemoteLibraryTester = @MainActor (RemoteLibraryKind, [String]) async throws -> Void

/// The result line of a Test action: "Connected" or "<kind> test failed: <reason>".
@MainActor
func remoteLibraryTestResult(_ kind: RemoteLibraryKind, values: [String], tester: RemoteLibraryTester) async -> (message: String, ok: Bool) {
    do {
        try await tester(kind, values)
        return (L10n.connected, true)
    } catch {
        let reason = error.localizedDescription
        return (kind.testFailed(reason.isEmpty ? L10n.failed : reason), false)
    }
}
